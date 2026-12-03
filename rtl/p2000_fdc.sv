//-----------------------------------------------------------------------------
// µPD765 subset for the P2000 extension board (docs/disk-spec.md §1.4, §3),
// with raw .dsk images on two MiSTer SD slots.
//
// CPU side: MSR (port 8C), data register (8D), control latch (port 90:
// bit 0 data transfer select (DACK), bit 1 TC, bit 2 = 1 FDC enabled
// (0 = held in reset), bit 3 motor). DMA mode as Specify 03 60 34 sets it:
// in the execution phase every byte is a DRQ (port 90 bit 0 read) answered
// by an access to 8D with latch bit 0 set; INT only at the result phase (and
// after Seek / Recalibrate, until Sense Interrupt Status).
//
// Drives: unit 1 = drive 1 (SD slot img 0), unit 2 = drive 2 (slot 1);
// units 0 and 3 are absent. Images are raw sector dumps: 16 sectors of 256
// bytes per track, track (cyl * sides + head) at 4096 bytes each; the size
// gives the geometry (§4.2). The sector ID cylinder on P2000 disks is the
// physical one + 1 and is not checked: sectors are found by head position.
//
// One 4 KB track buffer for both drives, read from the SD card in one
// 8-block request when a command needs another track; written sectors make
// it dirty, written back before another track is read and when the motor
// goes off.
//
// Not ready: a data command on a drive without an image (or with the motor
// off) never sees an index hole; the board then pulls /FNR low (500 ms), CTC
// ch1 interrupts and the software gives up. /FNR goes high again at the end
// of the command or an FDC reset.
//
// Timing: a byte every 32 us (250 kbit/s, MFM), INT 80 us after the last
// byte (the CPU writes TC in that window), seek 1 ms + 3 ms per step.
//-----------------------------------------------------------------------------

module p2000_fdc #(
  parameter int CLK_HZ = 60000000
) (
  input  logic        clk,
  input  logic        reset,

  // CPU
  input  logic        sel_fdc,         // ports 8C-8F
  input  logic        sel_ctl,         // ports 90-93
  input  logic        a0,
  input  logic        rd,              // one clock per IN
  input  logic        wr,              // one clock per OUT
  input  logic  [7:0] din,
  output logic  [7:0] dout,
  output logic        intr,            // FDC INT (to CTC ch0)
  output logic        fnr_n,           // floppy not ready (to CTC ch1)

  // images (2 drives)
  input  logic  [1:0] img_mounted,
  input  logic        img_readonly,
  input  logic [63:0] img_size,
  input  logic        wprot,           // OSD write protect
  output logic [31:0] sd_lba,
  output logic  [1:0] sd_rd,
  output logic  [1:0] sd_wr,
  input  logic  [1:0] sd_ack,
  input  logic [13:0] sd_buff_addr,
  input  logic  [7:0] sd_buff_dout,
  output logic  [7:0] sd_buff_din,
  input  logic        sd_buff_wr,

  output logic        busy             // activity (LED)
);

  localparam int T_BYTE = CLK_HZ / 31250;          // 32 us
  localparam int T_END  = CLK_HZ / 12500;          // 80 us
  localparam int T_SEEK = CLK_HZ / 1000;           // 1 ms
  localparam int T_STEP = CLK_HZ / 1000 * 3;       // 3 ms
  localparam int T_FNR  = CLK_HZ / 2;              // 500 ms

  // ---- drives -----------------------------------------------------------------
  logic [1:0] present = 2'b00, ro = 2'b00;
  logic [6:0] ncyl [2];
  logic       ds   [2];
  initial begin ncyl[0] = 7'd0; ncyl[1] = 7'd0; ds[0] = 1'b0; ds[1] = 1'b0; end

  function automatic logic [7:0] geom(input logic [63:0] sz);   // {ds, ncyl}
    case (sz)
      64'd143360: geom = {1'b0, 7'd35};
      64'd163840: geom = {1'b0, 7'd40};
      64'd286720: geom = {1'b1, 7'd35};
      64'd327680: geom = {1'b1, 7'd40};
      64'd655360: geom = {1'b1, 7'd80};
      default:    geom = sz >= 64'd4096 ? {1'b0, 7'(sz[63:12] > 80 ? 80 : sz[18:12])} : 8'd0;
    endcase
  endfunction

  // ---- control latch (port 90) --------------------------------------------------
  logic [3:0] latch = 4'd0;
  wire  dsel  = latch[0];
  wire  tc_l  = latch[1];
  wire  fres  = !latch[2] || reset;
  wire  motor = latch[3];

  // ---- track buffer -----------------------------------------------------------
  logic [11:0] b_addr;
  logic        b_we;
  logic  [7:0] b_d, b_q;
  dpram #(.AW(12)) tbuf (
    .clk(clk),
    .a_addr(b_addr), .a_we(b_we), .a_d(b_d), .a_q(b_q),
    .b_addr(sd_buff_addr[11:0]), .b_we(sd_buff_wr && sd_ack != 2'b00 && sd_rd_cmd),
    .b_d(sd_buff_dout), .b_q(sd_buff_din)
  );

  logic        tb_valid = 1'b0, tb_dirty = 1'b0;
  logic        tb_drv = 1'b0;
  logic [7:0]  tb_trk = 8'd0;
  logic        sd_rd_cmd = 1'b0;            // the SD transfer in progress is a read

  // ---- 765 state ------------------------------------------------------------
  typedef enum logic [3:0] {
    P_IDLE, P_CMD, P_SEEK, P_EXEC_LOAD, P_EXEC_WAIT, P_EXEC_XFER, P_EXEC_END, P_RESULT, P_HANG
  } ph_t;
  ph_t ph = P_IDLE;

  logic [7:0] cmd = 8'd0;
  logic [7:0] prm [8];
  logic [3:0] np = 4'd0, nparam = 4'd0;
  logic [7:0] res [7];
  logic [2:0] nr = 3'd0, nres = 3'd0;
  logic [6:0] pcn [4];
  logic       int_seek = 1'b0;               // INT from Seek / Recalibrate / reset
  logic [7:0] seek_st0 = 8'd0;
  logic [1:0] seek_unit = 2'd0;
  logic       int_res = 1'b0;                // INT for the result phase
  logic [3:0] seeking = 4'd0;

  logic [1:0]  unit;
  logic        head;
  logic [7:0]  r_sec, eot;
  logic [8:0]  bi;                           // byte in sector (0-255; 256 = done)
  logic        writing, fmt, rdtrack, readid;
  logic        drq = 1'b0;
  logic        tc_seen = 1'b0;
  logic        en_err = 1'b0;
  logic        sec_done = 1'b0;              // sector r_sec has been transferred
  logic        err = 1'b0;                   // the result bytes are already set (error / Read ID)
  logic        fill_run = 1'b0;              // Format: the track is filled with the filler byte
  logic [11:0] fill_a = 12'd0;
  logic [1:0]  fmt_k = 2'd0;
  logic [4:0]  fmt_n = 5'd0;
  logic [31:0] tmr = 32'd0;
  logic [31:0] fnr_t = 32'd0;
  logic        exec_data;                    // a data command is executing

  initial for (int i = 0; i < 4; i++) pcn[i] = 7'd0;

  wire drv = unit == 2'd2;                   // unit 1 -> drive 0, unit 2 -> drive 1
  wire unit_ok = unit == 2'd1 || unit == 2'd2;
  wire [7:0] trk = 8'(pcn[unit]) * (ds[drv] ? 8'd2 : 8'd1) + {7'd0, head};

  function automatic logic [3:0] cmd_len(input logic [7:0] c);
    case (c[4:0])
      5'h03: cmd_len = 4'd2;                // Specify
      5'h04: cmd_len = 4'd1;                // Sense Drive Status
      5'h05, 5'h06, 5'h02, 5'h09, 5'h0C: cmd_len = 4'd8;   // Write, Read, Read Track
      5'h07: cmd_len = 4'd1;                // Recalibrate
      5'h08: cmd_len = 4'd0;                // Sense Interrupt Status
      5'h0A: cmd_len = 4'd1;                // Read ID
      5'h0D: cmd_len = 4'd5;                // Format Track
      5'h0F: cmd_len = 4'd2;                // Seek
      default: cmd_len = 4'd0;
    endcase
  endfunction

  // MSR
  logic [7:0] msr;
  always_comb begin
    case (ph)
      P_IDLE:   msr = 8'h80;
      P_CMD:    msr = 8'h90;
      P_RESULT: msr = 8'hD0;
      P_SEEK:   msr = 8'h80;                 // seeks run in the background (D0B-D3B below)
      default:  msr = writing ? 8'h10 : 8'h50;
    endcase
    msr = msr | {4'd0, seeking};
    if (fres) msr = 8'h00;
  end

  wire dack = sel_fdc && a0 && dsel && (ph == P_EXEC_XFER);
  always_comb begin
    dout = 8'hFF;
    if (sel_ctl) dout = {7'd0, drq};
    else if (sel_fdc) begin
      if (!a0) dout = msr;
      else if (dack) dout = b_q;
      else if (ph == P_RESULT) dout = res[nr];
      else dout = 8'hFF;
    end
  end

  assign intr  = int_seek || int_res;
  assign busy  = ph != P_IDLE || sd_rd != 2'b00 || sd_wr != 2'b00;
  assign fnr_n = !(exec_data && fnr_t >= 32'(T_FNR));
  assign exec_data = ph == P_EXEC_LOAD || ph == P_EXEC_WAIT || ph == P_HANG;

  // ---- SD ---------------------------------------------------------------------
  // write back / load requests from the command side
  logic       need_load = 1'b0;
  logic       ld_drv = 1'b0;
  logic [7:0] ld_trk = 8'd0;
  logic [1:0] sd_ack_q = 2'b00;
  typedef enum logic [2:0] {S_IDLE, S_WB, S_WB_ACK, S_RD, S_RD_ACK} sd_t;
  sd_t sst = S_IDLE;
  logic motor_q = 1'b0;

  // track buffer port A: the command side (b_addr / b_we / b_d set below)
  wire [11:0] sec_addr = {r_sec[3:0] - 4'd1, bi[7:0]};

  always_ff @(posedge clk) begin
    sd_ack_q <= sd_ack;
    motor_q  <= motor;

    // mounts
    for (int i = 0; i < 2; i++) if (img_mounted[i]) begin
      present[i] <= img_size != 64'd0;
      ro[i]      <= img_readonly;
      {ds[i], ncyl[i]} <= geom(img_size);
      if (tb_drv == 1'(i)) begin tb_valid <= 1'b0; tb_dirty <= 1'b0; end
    end

    case (sst)
      S_IDLE:
        if (tb_dirty && (need_load || (!motor && motor_q) || (!motor && ph == P_IDLE))) begin
          sd_lba <= {21'd0, tb_trk, 3'd0}; sd_rd_cmd <= 1'b0;
          if (tb_drv) sd_wr[1] <= 1'b1; else sd_wr[0] <= 1'b1;
          sst <= S_WB;
        end else if (need_load) begin
          tb_valid <= 1'b0; tb_drv <= ld_drv; tb_trk <= ld_trk;
          sd_lba <= {21'd0, ld_trk, 3'd0}; sd_rd_cmd <= 1'b1;
          if (ld_drv) sd_rd[1] <= 1'b1; else sd_rd[0] <= 1'b1;
          sst <= S_RD;
        end
      S_WB:     if (sd_ack != 2'b00) begin sd_wr <= 2'b00; sst <= S_WB_ACK; end
      S_WB_ACK: if (sd_ack == 2'b00 && sd_ack_q != 2'b00) begin tb_dirty <= 1'b0; sst <= S_IDLE; end
      S_RD:     if (sd_ack != 2'b00) begin sd_rd <= 2'b00; sst <= S_RD_ACK; end
      S_RD_ACK: if (sd_ack == 2'b00 && sd_ack_q != 2'b00) begin tb_valid <= 1'b1; sst <= S_IDLE; end
      default:  sst <= S_IDLE;
    endcase

    // ---- control latch ----
    if (sel_ctl && wr) latch <= din[3:0];
    if (reset) latch <= 4'd0;

    // ---- the 765 ----
    if (tc_l) tc_seen <= 1'b1;
    if (exec_data) begin if (fnr_t != 32'hFFFFFFFF) fnr_t <= fnr_t + 32'd1; end
    else fnr_t <= 32'd0;

    b_we <= 1'b0;
    if (fres) begin
      ph <= P_IDLE; int_res <= 1'b0; drq <= 1'b0; seeking <= 4'd0;
      // No polling interrupt after the reset: the drive motors are off
      // then, so READY does not change (ifilot p2000m-emulator raises none
      // either). MCPM programs CTC ch0 after enabling the controller and
      // waits for its Recalibrate's INT edge; a pending polling INT would
      // hide that edge. The monitor accepts 80 from Sense Interrupt.
      int_seek <= 1'b0;
      need_load <= 1'b0;
    end else begin
      if (need_load && sst == S_RD) need_load <= 1'b0;

      // background seek
      if (seeking != 4'd0) begin
        if (tmr != 0) tmr <= tmr - 32'd1;
        else begin seeking <= 4'd0; int_seek <= 1'b1; end
      end

      case (ph)
        P_IDLE:
          if (sel_fdc && a0 && wr) begin
            cmd <= din; np <= 4'd0; nparam <= cmd_len(din);
            int_res <= 1'b0;
            if (din[4:0] == 5'h08) begin                       // Sense Interrupt Status
              if (int_seek) begin
                res[0] <= seek_st0 | {6'd0, seek_unit}; res[1] <= 8'(pcn[seek_unit]);
                nres <= 3'd2; int_seek <= 1'b0;
              end else begin res[0] <= 8'h80; nres <= 3'd1; end
              nr <= 3'd0; ph <= P_RESULT;
            end else if (cmd_len(din) == 4'd0) begin            // invalid
              res[0] <= 8'h80; nres <= 3'd1; nr <= 3'd0; ph <= P_RESULT;
            end else ph <= P_CMD;
          end

        P_CMD:
          if (sel_fdc && a0 && wr) begin
            prm[np[2:0]] <= din;
            if (np + 4'd1 == nparam) begin : start
              logic [1:0] u; logic h;
              u = np == 4'd0 ? din[1:0] : prm[0][1:0];
              h = np == 4'd0 ? din[2]   : prm[0][2];
              unit <= u; head <= h;
              case (cmd[4:0])
                5'h03: ph <= P_IDLE;                                   // Specify
                5'h04: begin                                           // Sense Drive Status
                  res[0] <= {1'b0,
                             (u == 2'd1 && (ro[0] || wprot)) || (u == 2'd2 && (ro[1] || wprot)),
                             u == 2'd1 ? present[0] : u == 2'd2 ? present[1] : 1'b0,
                             pcn[u] == 7'd0,
                             u == 2'd1 ? ds[0] : u == 2'd2 ? ds[1] : 1'b0,
                             h, u};
                  nres <= 3'd1; nr <= 3'd0; ph <= P_RESULT;
                end
                5'h07, 5'h0F: begin                                    // Recalibrate, Seek
                  logic [6:0] to; logic [6:0] steps;
                  to = cmd[4:0] == 5'h07 ? 7'd0 : din[6:0];
                  steps = to > pcn[u] ? to - pcn[u] : pcn[u] - to;
                  pcn[u] <= to;
                  seek_unit <= u;
                  seek_st0 <= (u == 2'd1 || u == 2'd2) ? 8'h20 : 8'h68;
                  seeking[u] <= 1'b1;
                  tmr <= 32'(T_SEEK) + 32'(T_STEP) * 32'(steps);
                  ph <= P_IDLE;
                end
                default: begin                                         // data commands
                  writing <= cmd[4:0] == 5'h05 || cmd[4:0] == 5'h09;
                  fmt     <= cmd[4:0] == 5'h0D;
                  rdtrack <= cmd[4:0] == 5'h02;
                  readid  <= cmd[4:0] == 5'h0A;
                  r_sec   <= cmd[4:0] == 5'h02 ? 8'd1 : prm[3];
                  eot     <= prm[5];
                  bi <= 9'd0; tc_seen <= tc_l; en_err <= 1'b0; err <= 1'b0; sec_done <= 1'b0;
                  fmt_k <= 2'd0; fmt_n <= 5'd0;
                  ph <= P_EXEC_LOAD;
                end
              endcase
            end else np <= np + 4'd1;
          end

        P_EXEC_LOAD: begin
          // find the track; no image / motor off: hang until /FNR and a reset
          if (!unit_ok || !present[drv] || !motor) ph <= P_HANG;
          else if (pcn[unit] >= ncyl[drv] || (head && !ds[drv])) begin
            res[0] <= {2'b01, 3'b000, head, unit}; res[1] <= 8'h04; res[2] <= 8'h00;    // no data
            res[3] <= prm[1]; res[4] <= prm[2]; res[5] <= prm[3]; res[6] <= prm[4];
            err <= 1'b1; tmr <= 32'(T_END); ph <= P_EXEC_END;
          end else if (tb_valid && tb_drv == drv && tb_trk == trk) begin
            if (writing && (ro[drv] || wprot)) begin
              res[0] <= {2'b01, 3'b000, head, unit}; res[1] <= 8'h02; res[2] <= 8'h00;  // not writable
              res[3] <= prm[1]; res[4] <= prm[2]; res[5] <= prm[3]; res[6] <= prm[4];
              err <= 1'b1; tmr <= 32'(T_END); ph <= P_EXEC_END;
            end else if (readid) begin
              res[0] <= {5'd0, head, unit}; res[1] <= 8'h00; res[2] <= 8'h00;
              res[3] <= 8'(pcn[unit]) + 8'd1; res[4] <= {7'd0, head}; res[5] <= 8'd1; res[6] <= 8'd1;
              err <= 1'b1; tmr <= 32'(T_END); ph <= P_EXEC_END;
            end else if (!fmt && (r_sec == 8'd0 || r_sec > 8'd16)) begin
              res[0] <= {2'b01, 3'b000, head, unit}; res[1] <= 8'h04; res[2] <= 8'h00;
              res[3] <= prm[1]; res[4] <= prm[2]; res[5] <= r_sec; res[6] <= prm[4];
              err <= 1'b1; tmr <= 32'(T_END); ph <= P_EXEC_END;
            end else begin tmr <= 32'(T_BYTE); ph <= P_EXEC_WAIT; end
          end else if (!need_load && sst == S_IDLE) begin
            need_load <= 1'b1; ld_drv <= drv; ld_trk <= trk;
          end
        end

        P_EXEC_WAIT:                       // the next byte comes under the head
          if ((tc_seen || tc_l) && !fmt) begin tmr <= 32'(T_END); ph <= P_EXEC_END; end   // TC between bytes
          else if (tmr != 0) tmr <= tmr - 32'd1;
          else begin
            // the next sector starts only now (a TC before this ends the command at R + 1)
            if (fmt) b_addr <= 12'd0;
            else if (sec_done) begin b_addr <= {r_sec[3:0], 8'd0}; r_sec <= r_sec + 8'd1; sec_done <= 1'b0; end
            else b_addr <= sec_addr;
            drq <= 1'b1; ph <= P_EXEC_XFER;
          end

        P_EXEC_XFER:
          if (dack && (rd || wr)) begin : xfer
            logic last;
            drq <= 1'b0;
            if (fmt) begin
              // 4 ID bytes per sector; the data is the filler byte
              fmt_k <= fmt_k + 2'd1;
              last = fmt_k == 2'd3;
              if (last) fmt_n <= fmt_n + 5'd1;
              if (last && fmt_n + 5'd1 == prm[2][4:0]) begin
                fill_run <= 1'b1; fill_a <= 12'd0; tmr <= 32'(T_END); ph <= P_EXEC_END;
              end else begin tmr <= 32'(T_BYTE); ph <= P_EXEC_WAIT; end
            end else begin
              if (wr) begin b_d <= din; b_we <= 1'b1; b_addr <= sec_addr; tb_dirty <= 1'b1; end
              if (bi == 9'd255) begin
                // end of the sector
                bi <= 9'd0;
                if (tc_seen || tc_l || r_sec == eot) begin
                  en_err <= !(tc_seen || tc_l) && r_sec == eot;
                  tmr <= 32'(T_END); ph <= P_EXEC_END;
                end else begin sec_done <= 1'b1; tmr <= 32'(T_BYTE); ph <= P_EXEC_WAIT; end
              end else begin
                bi <= bi + 9'd1;
                if (tc_seen || tc_l) begin tmr <= 32'(T_END); ph <= P_EXEC_END; end   // TC mid-sector
                else begin tmr <= 32'(T_BYTE); ph <= P_EXEC_WAIT; end
              end
            end
          end else if ((tc_seen || tc_l) && !fmt) begin
            drq <= 1'b0; tmr <= 32'(T_END); ph <= P_EXEC_END;
          end

        P_EXEC_END:
          if (tmr != 0 || fill_run) begin if (tmr != 0) tmr <= tmr - 32'd1; end
          else begin
            if (err) ;                                   // result already set
            else if (fmt) begin
              res[0] <= {5'd0, head, unit}; res[1] <= 8'h00; res[2] <= 8'h00;
              res[3] <= prm[1]; res[4] <= prm[2]; res[5] <= prm[3]; res[6] <= prm[4];
            end else if (en_err && !tc_seen && !tc_l) begin
              // the EOT sector ended without TC: end of cylinder
              res[0] <= {2'b01, 3'b000, head, unit}; res[1] <= 8'h80; res[2] <= 8'h00;
              res[3] <= prm[1] + 8'd1; res[4] <= prm[2]; res[5] <= 8'd1; res[6] <= prm[4];
            end else begin
              // TC (also inside the end window after the EOT sector): normal end
              res[0] <= {5'd0, head, unit}; res[1] <= 8'h00; res[2] <= 8'h00;
              if (r_sec == eot && (sec_done || bi == 9'd0)) begin res[3] <= prm[1] + 8'd1; res[5] <= 8'd1; end
              else begin res[3] <= prm[1]; res[5] <= r_sec + 8'd1; end
              res[4] <= prm[2]; res[6] <= prm[4];
            end
            nres <= 3'd7; nr <= 3'd0; int_res <= 1'b1; ph <= P_RESULT;
          end

        P_RESULT:
          if (sel_fdc && a0 && rd) begin
            int_res <= 1'b0;
            if (nr + 3'd1 == nres) ph <= P_IDLE; else nr <= nr + 3'd1;
          end

        P_HANG: ;                          // until /FNR makes the software reset the FDC

        default: ph <= P_IDLE;
      endcase
    end

    // Format: the filler byte into all 4096 bytes of the track
    if (fill_run) begin
      b_addr <= fill_a; b_d <= prm[4]; b_we <= 1'b1; tb_dirty <= 1'b1;
      fill_a <= fill_a + 12'd1;
      if (fill_a == 12'hFFF || fres) fill_run <= 1'b0;
    end
  end

endmodule
