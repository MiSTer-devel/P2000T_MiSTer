//-----------------------------------------------------------------------------
// Philips MDCR (mini digital cassette recorder) built into the P2000T,
// playing a .cas image (read only).
//
// The tape is generated on the fly from the image, as MAME's
// src/lib/formats/p2000t_cas.cpp lays it out (times in bit cells of
// 2 x 84 us = 168 us, MAME P2000_CLOCK_PERIOD x 2):
//
//   BOT gap 1 s | block 1 | block 2 | ... | EOT gap 1.8 s
//   block = start gap 515 ms | mark AA 00 00 AA | mark gap 85 ms |
//           record AA, header (32), data (1024), checksum (2, low first), AA |
//           end gap 155 ms
//
// .cas image: 1280 bytes per block; the 32-byte header is at offset 30h,
// the 1024 data bytes at offset 100h (MAME p2000t_cas_load). Bytes go to
// tape LSB first. The checksum (MAME update_chksum, "reverse engineered from
// monitor.rom 07AC-07C5") is computed per block after the download.
//
// The read side follows MAME's mdcr.cpp: each recorded bit flips the read
// clock RDC and sets the read data RDA; erased tape (gaps) gives no flips.
// MAME's phase decoder outputs the level after each mid-cell transition, so
// RDA is the inverted data bit when the tape moves forward and the data bit
// in reverse. The port mapping (rtl/p2000t.sv, MAME p2000t_port_202f_r and
// mdcr_device::rdc/rda) swaps RDC and RDA unless the forward motor is on.
//
// Motor: port 10 bit 3 forward (has priority), bit 2 reverse (MAME
// mdcr_device::fwd/rev). BET while moving at either end of the tape.
// Writing (WDA/WDC) is not modelled: the cassette reads as write-protected.
//-----------------------------------------------------------------------------

module p2000_mdcr #(
  parameter int AW = 16                 // image buffer: 64 KB = 51 blocks
) (
  input  logic        clk,              // 60 MHz
  input  logic        reset,            // mount / Rewind tape: back to BOT
  input  logic        eject,            // Eject tape: no cassette until the next mount

  // image download (ioctl)
  input  logic        dl,               // download in progress
  input  logic        dl_wr,
  input  logic [24:0] dl_addr,
  input  logic  [7:0] dl_data,

  input  logic        fwd,              // port 10 bit 3
  input  logic        rev,              // port 10 bit 2
  input  logic        turbo_osd,        // Tape speed = turbo (read at each motor start)
  output logic        turbo_req,

  output logic        cip,              // a cassette is in place (valid image)
  output logic        bet,              // at the beginning / end of the tape, moving
  output logic        rdc,              // MAME m_rdc
  output logic        rda,              // MAME m_rda

  output logic        loaded,           // a valid image is in the deck (not ejected)
  output logic        bad_image,        // size not a multiple of 1280 or too big
  output logic        moving,
  output logic        sec_tick,         // the position passed a whole second, forward
  output logic        sec_back,         // the same in reverse (elapsed time follows the position)
  output logic [24:0] position,         // in bit cells
  output logic [24:0] length,           // in bit cells
  output logic [15:0] total_sec,
  output logic        total_ok
);

  localparam int CELL_CLK = 10080;      // 168 us at 60 MHz
  localparam int TURBO_N  = 6;          // rtl/p2000_clocks.sv: CPU /4 = 15 MHz
  localparam int L_BOT = 5952;          // 1.000 s
  localparam int L_BOB = 3065;          // 0.515 s
  localparam int L_MRK = 32;
  localparam int L_MGP = 506;           // 0.085 s
  localparam int L_REC = 1060 * 8;
  localparam int L_END = 923;           // 0.155 s
  localparam int L_EOT = 10714;         // 1.800 s
  localparam int L_BLK = L_BOB + L_MRK + L_MGP + L_REC + L_END;
  localparam int CELLS_PER_SEC = 5952;

  // image buffer --------------------------------------------------------------
  logic [7:0]  mem [0:(1<<AW)-1];
  logic [AW-1:0] rd_addr;
  logic [7:0]  rd_q;
  always_ff @(posedge clk) begin
    if (dl_wr && dl_addr < (1 << AW)) mem[dl_addr[AW-1:0]] <= dl_data;
    rd_q <= mem[rd_addr];
  end

  // size and block count, counted during the download
  logic [24:0] dl_size = 25'd0;
  logic [10:0] blk_off = 11'd0;
  logic [6:0]  nblk = 7'd0;
  logic        dl_q = 1'b0;
  wire         dl_done = dl_q && !dl;
  always_ff @(posedge clk) begin
    dl_q <= dl;
    if (dl && !dl_q) begin dl_size <= 25'd0; blk_off <= 11'd0; nblk <= 7'd0; end
    else if (dl_wr) begin
      dl_size <= dl_addr + 25'd1;
      if (blk_off == 11'd1279) begin blk_off <= 11'd0; nblk <= nblk + 7'd1; end
      else blk_off <= blk_off + 11'd1;
    end
  end

  // checksums, computed after the download -----------------------------------
  logic [15:0] crc_tab [0:127];
  logic        crc_run = 1'b0;
  logic [6:0]  crc_blk = 7'd0;
  logic [10:0] crc_idx = 11'd0;         // 0..1055: header bytes then data bytes
  logic [1:0]  crc_ph = 2'd0;
  logic [15:0] crc = 16'd0;
  logic        crc_done = 1'b0;

  function automatic logic [15:0] crc_bit(input logic [15:0] de, input logic bit_in);
    logic [7:0] e, d;
    e = de[7:0] ^ {7'd0, bit_in};
    d = de[15:8];
    if (e[0]) begin e = e ^ 8'h02; d = d ^ 8'h40; end
    return {e[0], d, e[7:1]};           // rotate {d, e} right by 1
  endfunction

  function automatic logic [15:0] crc_byte(input logic [15:0] de, input logic [7:0] v);
    logic [15:0] c;
    c = de;
    for (int i = 0; i < 8; i++) c = crc_bit(c, v[i]);
    return c;
  endfunction

  wire [AW-1:0] blk_base_crc = AW'({crc_blk, 10'd0}) + AW'({crc_blk, 8'd0});
  wire [AW-1:0] crc_addr = blk_base_crc + (crc_idx < 11'd32 ? AW'(11'h30 + crc_idx) : AW'(11'h100 + crc_idx - 11'd32));

  // tape position --------------------------------------------------------------
  localparam logic [2:0] S_BOT = 3'd0, S_BOB = 3'd1, S_MRK = 3'd2, S_MGP = 3'd3, S_REC = 3'd4,
                         S_END = 3'd5, S_EOT = 3'd6;
  logic [2:0]  seg = S_BOT;
  logic [13:0] off = 14'd0;
  logic [6:0]  blk = 7'd0;
  logic [24:0] pos = 25'd0;

  function automatic logic [13:0] seg_len(input logic [2:0] s);
    case (s)
      S_BOT: return 14'(L_BOT);
      S_BOB: return 14'(L_BOB);
      S_MRK: return 14'(L_MRK);
      S_MGP: return 14'(L_MGP);
      S_REC: return 14'(L_REC);
      S_END: return 14'(L_END);
      default: return 14'(L_EOT);
    endcase
  endfunction

  wire [24:0] total = 25'(L_BOT) + 25'(L_EOT) + nblk * 25'(L_BLK);
  assign length   = total;
  assign position = pos;

  // Eject: the image stays in the buffer but the deck is empty (CIP low, so
  // BASIC does not load it at reset) until the next mount.
  logic inserted = 1'b0;
  always_ff @(posedge clk) begin
    if (dl) inserted <= 1'b1;
    else if (eject) inserted <= 1'b0;
  end

  wire img_ok = crc_done && nblk != 0 && dl_size == {11'd0, nblk, 7'd0} * 25'd10 && dl_size <= (1 << AW);
  wire valid  = img_ok && inserted;
  assign loaded    = valid;
  assign cip       = valid;
  assign bad_image = crc_done && !img_ok && dl_size != 0;

  wire motor = fwd | rev;
  assign moving = motor && valid;
  wire at_bot = seg == S_BOT && off == 14'd0;
  wire at_eot = seg == S_EOT && off == 14'(L_EOT - 1);
  assign bet = moving && (at_bot || at_eot);

  // turbo: Tape speed is taken at each motor start
  logic motor_q = 1'b0, turbo_l = 1'b0;
  always_ff @(posedge clk) begin
    motor_q <= motor;
    if (motor && !motor_q) turbo_l <= turbo_osd;
  end
  assign turbo_req = moving && turbo_l;

  // cell timer and bit emission
  logic [13:0] tmr = 14'd0;
  logic [2:0]  emit = 3'd0;             // pipeline: 1 address, 2 read, 3 data
  logic        e_fwd;
  logic [10:0] e_byte;
  logic [2:0]  e_bit;
  logic        e_mrk;
  logic [6:0]  e_blk;
  logic [15:0] e_crc;
  logic [12:0] sec_cnt = 13'd0;

  always_ff @(posedge clk) begin
    sec_tick <= 1'b0;
    sec_back <= 1'b0;

    // checksum walker
    if (dl) begin crc_run <= 1'b0; crc_done <= 1'b0; end
    else if (dl_done) begin
      crc_run <= nblk != 0; crc_done <= nblk == 0; crc_blk <= 7'd0; crc_idx <= 11'd0; crc_ph <= 2'd0; crc <= 16'd0;
    end else if (crc_run) begin
      crc_ph <= crc_ph + 2'd1;
      if (crc_ph == 2'd0) rd_addr <= crc_addr;
      if (crc_ph == 2'd3) begin
        if (crc_idx == 11'd1055) begin
          crc_tab[crc_blk] <= crc_byte(crc, rd_q);
          crc <= 16'd0; crc_idx <= 11'd0;
          if (crc_blk == nblk - 7'd1) begin crc_run <= 1'b0; crc_done <= 1'b1; end
          else crc_blk <= crc_blk + 7'd1;
        end else begin
          crc <= crc_byte(crc, rd_q); crc_idx <= crc_idx + 11'd1;
        end
      end
    end

    if (reset || eject || dl) begin
      seg <= S_BOT; off <= 14'd0; blk <= 7'd0; pos <= 25'd0; tmr <= 14'd0; emit <= 3'd0;
      rdc <= 1'b0; rda <= 1'b0; sec_cnt <= 13'd0;
    end else if (!moving) begin
      tmr <= 14'd0;                     // the first step comes at once when the motor starts:
                                        // the monitor reads BET microseconds after starting
                                        // forward from BOT and takes BET as end of tape
    end else if (!crc_run) begin
      if (tmr != 0) tmr <= tmr - 14'd1;
      else begin
        tmr <= 14'(turbo_l ? CELL_CLK / TURBO_N - 1 : CELL_CLK - 1);
        if (fwd) begin
          if (!at_eot) begin
            pos <= pos + 25'd1;
            if (sec_cnt == 13'(CELLS_PER_SEC - 1)) begin sec_cnt <= 13'd0; sec_tick <= 1'b1; end
            else sec_cnt <= sec_cnt + 13'd1;
            if (off == seg_len(seg) - 14'd1) begin
              off <= 14'd0;
              case (seg)
                S_BOT: seg <= S_BOB;
                S_END: if (blk == nblk - 7'd1) seg <= S_EOT; else begin seg <= S_BOB; blk <= blk + 7'd1; end
                default: seg <= seg + 3'd1;
              endcase
            end else off <= off + 14'd1;
          end
        end else begin
          if (!at_bot) begin
            pos <= pos - 25'd1;
            if (sec_cnt == 13'd0) begin sec_cnt <= 13'(CELLS_PER_SEC - 1); sec_back <= 1'b1; end
            else sec_cnt <= sec_cnt - 13'd1;
            if (off == 14'd0) begin
              case (seg)
                S_BOB: if (blk == 7'd0) begin seg <= S_BOT; off <= 14'(L_BOT - 1); end
                       else begin seg <= S_END; blk <= blk - 7'd1; off <= 14'(L_END - 1); end
                S_EOT: begin seg <= S_END; off <= 14'(L_END - 1); end
                default: begin seg <= seg - 3'd1; off <= seg_len(seg - 3'd1) - 14'd1; end
              endcase
            end else off <= off - 14'd1;
          end
        end
        // the cell just entered: emit its bit if it is recorded. The cell is
        // the one at the *new* position; compute it one step later (emit = 1)
        emit <= 3'd1;
        e_fwd <= fwd;
      end
    end

    // bit emission pipeline (a few clocks after the cell step)
    if (emit == 3'd1) begin
      e_mrk  <= seg == S_MRK;
      e_byte <= off[13:3];
      e_bit  <= off[2:0];
      e_blk  <= blk;
      e_crc  <= crc_tab[blk];
      emit   <= (seg == S_MRK || seg == S_REC) ? 3'd2 : 3'd0;
    end else if (emit == 3'd2) begin
      rd_addr <= AW'({e_blk, 10'd0}) + AW'({e_blk, 8'd0}) +
                 (e_byte <= 11'd32 ? AW'(11'h30 + e_byte - 11'd1) : AW'(11'h100 + e_byte - 11'd33));
      emit <= 3'd3;
    end else if (emit == 3'd3) emit <= 3'd4;
    else if (emit == 3'd4) begin : emit_bit
      logic [7:0] v;
      if (e_mrk) v = (e_byte == 11'd0 || e_byte == 11'd3) ? 8'hAA : 8'h00;
      else if (e_byte == 11'd0 || e_byte == 11'd1059) v = 8'hAA;
      else if (e_byte == 11'd1057) v = e_crc[7:0];
      else if (e_byte == 11'd1058) v = e_crc[15:8];
      else v = rd_q;
      rdc <= ~rdc;
      rda <= e_fwd ? ~v[e_bit] : v[e_bit];
      emit <= 3'd0;
    end
  end

  // total time in seconds, once per download
  logic [24:0] tot_left = 25'd0;
  logic        tot_run = 1'b0;
  always_ff @(posedge clk) begin
    if (dl) begin total_ok <= 1'b0; tot_run <= 1'b0; end
    else if (crc_done && img_ok && !total_ok && !tot_run) begin tot_left <= total; total_sec <= 16'd0; tot_run <= 1'b1; end
    else if (tot_run) begin
      if (tot_left >= 25'(CELLS_PER_SEC)) begin tot_left <= tot_left - 25'(CELLS_PER_SEC); total_sec <= total_sec + 16'd1; end
      else begin tot_run <= 1'b0; total_ok <= 1'b1; end
    end
  end

endmodule
