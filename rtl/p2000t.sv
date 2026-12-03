//-----------------------------------------------------------------------------
// Philips P2000T machine (shared by the MiSTer top P2000T.sv and the
// simulation top verilator/p2000t_sim.sv).
//
//   Z80     t80sv_T80pa (ColecoAdam_MiSTer copy), 2.5 MHz from a 20 MHz
//           crystal (Field Support Manual p3-3); clock enables from
//           rtl/p2000_clocks.sv. No wait states: when the CPU and the video
//           fetch collide the CPU wins and the picture shows a short black
//           glitch (MMulator docs/P2000T-reference.md §4; not modelled).
//   Memory  (FSM-2 p10; T&M Reference Manual p101-103; MAME p2000t.cpp)
//           0000-0FFF  monitor ROM (4 KB)
//           1000-4FFF  cartridge slot 1 (16 KB, BASIC), FF when empty
//           5000-57FF  video RAM (24 rows x 80 bytes, 5780-57FF not shown)
//           5800-5FFF  nothing (T&M p103), reads FF; P2000M: attribute RAM,
//                      4 bits per character (docs/p2000m-spec.md)
//           6000-9FFF  RAM, 16 KB
//           A000-DFFF  extension RAM (Memory >= 32 KB)
//           E000-FFFF  extension RAM, 8 KB window (Memory >= 40 KB); with
//                      80 KB, six banks selected by OUT (94h),n (ifilot
//                      p2000t-ram-expansion-board; MAME ignores n >= banks)
//   I/O     (MAME p2000t_io, global mask FF; T&M Appendix B p120)
//           00-0F in   keyboard row 0-9 (10-15: FF); while port 10 bit 6
//                      (KBIEN) is set every row is selected: the AND of all
//           10-1F out  b0 cassette write data, b1 write command, b2 rewind,
//                      b3 forward, b6 KBIEN, b7 printer out
//           20-2F in   b0 printer in, b1 printer ready, b2 strap (0, as
//                      MAME), b3 /WEN, b4 /CIP, b5 /BET, b6 RDC, b7 /RDA
//                      (rtl/p2000_mdcr.sv; MAME swaps RDC/RDA unless the
//                      forward motor is on)
//           20-2F out  CP/M co-board latch (CP/M co-board On; see below)
//           30-3F out  scroll register (rtl/p2000_video.sv)
//           50-5F out  b0 beeper
//           70-7F out  DISAS (P2000M only): ignored (no video wait states)
//           88-8B      CTC (extension board, Disk drives On: rtl/p2000_ctc.sv);
//                      absent otherwise, so the monitor's initkey test finds
//                      no CTC and stays in IM 1
//           8C-8F      floppy controller MSR / data (rtl/p2000_fdc.sv)
//           90-93      floppy control latch; in: bit 0 DRQ
//           94    out  RAM bank (80 KB)
//           95-97      MultiWare RAM disk (CP/M co-board On: rtl/p2000_ramdisk.sv)
//           other in   FF
//   /INT    the video's 20 ms tick (DEW from the SAA5020, FSM p3-6) sets a
//           latch while KBIEN is 1; KBIEN = 0 clears it (the monitor's
//           keyscan at 0038 writes 00 then 40 to port 10; T&M p120 calls
//           bit 6 "keyboard reset interrupt"). IM 1.
//-----------------------------------------------------------------------------

module p2000t #(
  parameter FONT_HEX = "rtl/saa5050_font.hex"   // Quartus: relative to the project
) (
  input               clk,            // 60 MHz
  input               reset,          // active high, synchronous
  input               ce_cpu_p,
  input               ce_cpu_n,
  input               ce_pix,
  input        [1:0]  mem_size,       // 0 = 16 KB, 1 = 32 KB, 2 = 40 KB, 3 = 80 KB
  input               model_m,        // 1: P2000M (80-column video board, rtl/p2000m_video.sv)
  input               disk_en,        // extension board: CTC + floppy controller (rtl/p2000_fdc.sv)
  input               coboard_en,     // CP/M co-board (ifilot p2000m-cpm-coboard, CPLD rev 0.7)

  input               rom_wr,         // monitor ROM (0-0FFF) + cartridge (1000-4FFF)
  input        [14:0] rom_addr,
  input        [7:0]  rom_data,
  input        [15:0] cart_end,       // end of the loaded cartridge (1000 = none): reads above it are FF
  input               crom_wr,        // P2000M character ROM (3 KB)
  input        [11:0] crom_addr,
  input        [7:0]  crom_data,

  input        [79:0] kbd_matrix,     // 1 = pressed, bit row*8 + col

  // MDCR
  output              cas_fwd,
  output              cas_rev,
  output              cas_wda,
  output              cas_wdc,
  input               cas_cip,
  input               cas_bet,
  input               cas_wen,
  input               cas_rdc,
  input               cas_rda,

  // printer / serial port (25-pin, monitor Printer.asm): bit-banged by the
  // CPU. Port 10 bit 7 PRD is the inverted TxD (PRD = 1: start bit / 0
  // bit); port 20 bit 0 PRI is RxD (idle 1; read at reset: 1 = 1200 baud,
  // 0 = 300); port 20 bit 1 READY, 0 = ready (printer pin 20).
  output              ser_txd,
  input               ser_rxd,
  input               ser_ready_n,

  output              beeper,

  // floppy images (drive 1 = img 0, drive 2 = img 1)
  input        [1:0]  fd_mounted,
  input               fd_readonly,
  input        [63:0] fd_size,
  input               fd_wprot,
  output       [31:0] fd_lba,
  output       [1:0]  fd_rd,
  output       [1:0]  fd_wr,
  input        [1:0]  fd_ack,
  input        [13:0] fd_buff_addr,
  input        [7:0]  fd_buff_dout,
  output       [7:0]  fd_buff_din,
  input               fd_buff_wr,
  output              fd_busy,

  // DDR3 (the MultiWare RAM disk, rtl/p2000_ramdisk.sv)
  input               ddr_busy,
  output       [28:0] ddr_addr,
  output              ddr_rd,
  output              ddr_we,
  output       [63:0] ddr_din,
  output       [7:0]  ddr_be,
  input        [63:0] ddr_dout,
  input               ddr_dout_ready,

  // video
  output              vid_r, vid_g, vid_b,
  output              hsync, vsync, hblank, vblank,

  // debug taps
  output       [15:0] dbg_a,
  output       [7:0]  dbg_di,
  output       [7:0]  dbg_do,
  output              dbg_m1_n,
  output              dbg_mreq_n,
  output              dbg_iorq_n,
  output              dbg_rd_n,
  output              dbg_wr_n,
  output              dbg_rfsh_n,
  output              dbg_int_n,
  output       [211:0] dbg_reg
);

  wire        reset_n = ~reset;

  // CPU ---------------------------------------------------------------------
  wire [15:0] a;
  wire [7:0]  d_from_cpu;
  logic [7:0] d_to_cpu;
  wire        m1_n, mreq_n, iorq_n, rd_n, wr_n, rfsh_n, halt_n;
  wire        irq_n;

  t80sv_T80pa #(.Mode(0)) cpu (
    .RESET_n(reset_n), .CLK(clk), .CEN_p(ce_cpu_p), .CEN_n(ce_cpu_n),
    .WAIT_n(1'b1), .INT_n(irq_n), .NMI_n(1'b1), .BUSRQ_n(1'b1),
    .OUT0(1'b0), .DI(d_to_cpu), .R800_mode(1'b0), .DIRSet(1'b0), .DIR(212'd0),
    .M1_n(m1_n), .MREQ_n(mreq_n), .IORQ_n(iorq_n), .RD_n(rd_n), .WR_n(wr_n),
    .RFSH_n(rfsh_n), .HALT_n(halt_n), .BUSAK_n(), .A(a), .DO(d_from_cpu), .REG(dbg_reg));

  // Decode ------------------------------------------------------------------
  wire mem   = ~mreq_n & rfsh_n;
  wire mem_w = mem & ~wr_n;
  wire io    = ~iorq_n & m1_n;
  wire io_rd = io & ~rd_n;
  wire io_wr = io & ~wr_n;
  reg  io_wr_q = 1'b0;
  always @(posedge clk) io_wr_q <= io_wr;
  wire io_wr_s = io_wr & ~io_wr_q;      // one clock per OUT
  reg  io_rd_q = 1'b0;
  reg  [7:0] io_rd_port = 8'd0;
  always @(posedge clk) begin io_rd_q <= io_rd; if (io_rd) io_rd_port <= a[7:0]; end
  wire io_rd_e = ~io_rd & io_rd_q;      // one clock after each IN (the data has been taken)

  // CP/M co-board (ifilot p2000m-cpm-coboard; p2000m-emulator
  // docs/bank-switching.md and technical-notes.md). A write to any port
  // 20-2F latches D7 = CP/M map, D0 = window enable and A13-A11 = window
  // bank (OUT (n),A puts A on A15-A8). Reset clears the latch, not the RAM.
  // The CP/M map:
  //   0000-1FFF  RAM 8000-9FFF      2000-3FFF  RAM 6000-7FFF
  //   4000-7FFF  RAM A000-DFFF, or co-board bank 1-7 when the window is on
  //   8000-9FFF  E000-FFFF (the bank selected by port 94)
  //   A000-DFFF  co-board bank 0 (16 KB)
  //   E000-EFFF  cartridge 2000-2FFF (read only)
  //   F000-FFFF  video and attribute RAM 5000-5FFF
  reg        cpm = 1'b0, win_en = 1'b0;
  reg  [2:0] win_bank = 3'd0;
  always @(posedge clk)
    if (reset || !coboard_en) begin cpm <= 1'b0; win_en <= 1'b0; win_bank <= 3'd0; end
    else if (io_wr_s && a[7:4] == 4'h2) begin cpm <= d_from_cpu[7]; win_en <= d_from_cpu[0]; win_bank <= a[13:11]; end

  wire cob_win = cpm && a[15:14] == 2'b01 && win_en && win_bank != 3'd0;
  wire cob_sel = cob_win || (cpm && (a[15:13] == 3'b101 || a[15:13] == 3'b110));
  logic [15:0] ma;                     // the address in the normal map
  always_comb begin
    ma = a;
    if (cpm) case (a[15:12])
      4'h0, 4'h1: ma = {3'b100, a[12:0]};
      4'h2, 4'h3: ma = {3'b011, a[12:0]};
      4'h4, 4'h5, 4'h6, 4'h7, 4'h8, 4'h9: ma = a + 16'h6000;
      4'hE: ma = {4'h2, a[11:0]};
      4'hF: ma = {4'h5, a[11:0]};
      default: ma = a;                 // A000-DFFF: co-board
    endcase
  end

  wire mon_sel  = ma[15:12] == 4'h0;
  wire cart_sel = ma[15:12] >= 4'h1 && ma[15:12] <= 4'h4;
  wire vram_sel = ma[15:11] == 5'b01010 && !cob_sel;     // 5000-57FF
  wire attr_sel = ma[15:11] == 5'b01011 && model_m && !cob_sel;  // 5800-5FFF (P2000M)
  wire ram_sel  = (ma[15:13] == 3'b011 || ma[15:13] == 3'b100) && !cob_sel;  // 6000-9FFF
  wire ext_sel  = (ma[15:13] == 3'b101 || ma[15:13] == 3'b110) && mem_size != 2'd0 && !cob_sel;  // A000-DFFF
  wire bnk_sel  = ma[15:13] == 3'b111 && mem_size[1] && !cob_sel;  // E000-FFFF

  // ROM: monitor + cartridge (20 KB) ---------------------------------------
  reg  [7:0] rom [0:20479];
  reg  [7:0] rom_q;
  always @(posedge clk) begin
    if (rom_wr && rom_addr < 15'd20480) rom[rom_addr] <= rom_data;
    rom_q <= rom[ma[14:0] < 15'd20480 ? ma[14:0] : 15'd0];
  end

  // video RAM (dual port: CPU / video) -------------------------------------
  wire [7:0] vram_q, vram_vq;
  wire [10:0] vram_va;
  dpram #(.AW(11)) vram (
    .clk(clk),
    .a_addr(a[10:0]), .a_we(mem_w & vram_sel), .a_d(d_from_cpu), .a_q(vram_q),
    .b_addr(vram_va), .b_we(1'b0), .b_d(8'd0), .b_q(vram_vq)
  );

  // P2000M attribute RAM (4 bits per character; bits 7-4 read 1)
  wire [7:0] attr_q, attr_vq;
  dpram #(.AW(11)) aram (
    .clk(clk),
    .a_addr(a[10:0]), .a_we(mem_w & attr_sel), .a_d({4'hF, d_from_cpu[3:0]}), .a_q(attr_q),
    .b_addr(vram_va), .b_we(1'b0), .b_d(8'd0), .b_q(attr_vq)
  );

  // RAM 16 KB + extension 16 KB + 6 x 8 KB banks ---------------------------
  reg  [7:0] ram [0:16383];
  reg  [7:0] ram_q;
  wire [13:0] ram_a = ma[13:0] - 14'h2000;             // 6000-9FFF -> 0000-3FFF
  always @(posedge clk) begin
    if (mem_w & ram_sel) ram[ram_a] <= d_from_cpu;
    ram_q <= ram[ram_a];
  end
  reg  [7:0] xram [0:16383];
  reg  [7:0] xram_q;
  wire [13:0] xram_a = ma[13:0] - 14'h2000;             // A000-DFFF -> 0000-3FFF
  always @(posedge clk) begin
    if (mem_w & ext_sel) xram[xram_a] <= d_from_cpu;
    xram_q <= xram[xram_a];
  end
  reg  [2:0] bank = 3'd0;
  reg  [7:0] bram [0:49151];
  reg  [7:0] bram_q;
  wire [15:0] bram_a = {bank, a[12:0]};
  always @(posedge clk) begin
    if (mem_w & bnk_sel) bram[bram_a] <= d_from_cpu;
    bram_q <= bram[bram_a];
  end

  // co-board SRAM: 8 x 16 KB (bank 0 at A000-DFFF, 1-7 in the window)
  reg  [7:0] cob [0:131071];
  reg  [7:0] cob_q;
  wire [16:0] cob_a = cob_win ? {win_bank, a[13:0]} : {3'd0, a[13:0] - 14'h2000};
  always @(posedge clk) begin
    if (mem_w & cob_sel) cob[cob_a] <= d_from_cpu;
    cob_q <= cob[cob_a];
  end

  // Output ports -------------------------------------------------------------
  reg [7:0] p10 = 8'h00, p30 = 8'h00, p50 = 8'h00;
  always @(posedge clk) begin
    if (reset) begin p10 <= 8'h00; p30 <= 8'h00; p50 <= 8'h00; bank <= 3'd0; end
    else if (io_wr_s) begin
      case (a[7:4])
        4'h1: p10 <= d_from_cpu;
        4'h3: p30 <= d_from_cpu;
        4'h5: p50 <= d_from_cpu;
        default: ;
      endcase
      if (a[7:0] == 8'h94 && mem_size == 2'd3 && d_from_cpu < 8'd6) bank <= d_from_cpu[2:0];
    end
  end
  wire kbien = p10[6];
  assign cas_wda = p10[0];
  assign cas_wdc = p10[1];
  assign cas_rev = p10[2];
  assign cas_fwd = p10[3];
  assign beeper  = p50[0];

  // Video --------------------------------------------------------------------
  wire        t_irq, t_r, t_g, t_b, t_hs, t_vs, t_hb, t_vb;
  wire [10:0] t_va;
  p2000_video #(.FONT_HEX(FONT_HEX)) video (
    .clk(clk), .ce_pix(ce_pix), .scroll(p30), .vram_addr(t_va), .vram_q(vram_vq),
    .irq(t_irq), .r(t_r), .g(t_g), .b(t_b),
    .hsync(t_hs), .vsync(t_vs), .hblank(t_hb), .vblank(t_vb));

  // P2000M: mono, shown as white here (P2000T.sv colours it)
  wire        m_irq, m_pix, m_hs, m_vs, m_hb, m_vb;
  wire [10:0] m_va;
  p2000m_video mvideo (
    .clk(clk), .ce_pix(ce_pix), .vram_addr(m_va), .vram_q(vram_vq), .attr_q(attr_vq[3:0]),
    .crom_wr(crom_wr), .crom_addr(crom_addr), .crom_data(crom_data),
    .line11(), .irq(m_irq), .pix(m_pix),
    .hsync(m_hs), .vsync(m_vs), .hblank(m_hb), .vblank(m_vb));

  assign vram_va = model_m ? m_va : t_va;
  wire   vid_irq = model_m ? m_irq : t_irq;
  assign vid_r   = model_m ? m_pix : t_r;
  assign vid_g   = model_m ? m_pix : t_g;
  assign vid_b   = model_m ? m_pix : t_b;
  assign hsync   = model_m ? m_hs : t_hs;
  assign vsync   = model_m ? m_vs : t_vs;
  assign hblank  = model_m ? m_hb : t_hb;
  assign vblank  = model_m ? m_vb : t_vb;

  // Interrupt latch: set by the 20 ms tick while KBIEN = 1, cleared by KBIEN = 0
  reg int_ff = 1'b0;
  always @(posedge clk) begin
    if (reset || !kbien) int_ff <= 1'b0;
    else if (vid_irq) int_ff <= 1'b1;
  end

  // Extension board (docs/disk-spec.md): CTC 88-8B, FDC 8C-8F, control 90-93.
  // With the board in, its CTC is the only interrupt source (LOCK-N): the
  // 20 ms tick clocks CTC channel 3 and the monitor switches to IM 2.
  wire ctc_sel = disk_en && a[7:2] == 6'b100010;
  wire fdc_sel = disk_en && a[7:2] == 6'b100011;
  wire ctl_sel = disk_en && a[7:2] == 6'b100100;
  wire [7:0] ctc_q, ctc_vec, fdc_q;
  wire ctc_int_n, fdc_int, fdc_fnr_n;
  wire iack = ~m1_n & ~iorq_n;
  wire m1rd = ~m1_n & ~mreq_n & ~rd_n;
  reg  m1rd_q = 1'b0;
  reg  [7:0] m1_byte = 8'd0;
  always @(posedge clk) begin m1rd_q <= m1rd; if (m1rd) m1_byte <= d_to_cpu; end

  p2000_ctc ctc (
    .clk(clk), .reset(reset || !disk_en), .ce(ce_cpu_p),
    .cs(ctc_sel & io), .ch(a[1:0]), .wr(io_wr_s), .din(d_from_cpu), .dout(ctc_q),
    .trg({vid_irq, 1'b0, fdc_fnr_n, fdc_int}),
    .iack(iack), .vector(ctc_vec), .m1_fetch(m1rd_q & ~m1rd), .m1_data(m1_byte), .int_n(ctc_int_n));

  wire rd_fdc = io_rd_e && disk_en && io_rd_port[7:2] == 6'b100011;
  p2000_fdc fdc (
    .clk(clk), .reset(reset || !disk_en),
    .sel_fdc((fdc_sel & io) | rd_fdc), .sel_ctl(ctl_sel & io), .a0(rd_fdc ? io_rd_port[0] : a[0]),
    .rd(rd_fdc), .wr(io_wr_s), .din(d_from_cpu), .dout(fdc_q),
    .intr(fdc_int), .fnr_n(fdc_fnr_n),
    .img_mounted(fd_mounted), .img_readonly(fd_readonly), .img_size(fd_size), .wprot(fd_wprot),
    .sd_lba(fd_lba), .sd_rd(fd_rd), .sd_wr(fd_wr), .sd_ack(fd_ack),
    .sd_buff_addr(fd_buff_addr), .sd_buff_dout(fd_buff_dout), .sd_buff_din(fd_buff_din),
    .sd_buff_wr(fd_buff_wr), .busy(fd_busy));

  assign irq_n = disk_en ? ctc_int_n : ~int_ff;

  // MultiWare RAM disk (ports 95-97, with the co-board)
  wire [7:0] rdk_q;
  p2000_ramdisk ramdisk (
    .clk(clk), .en(coboard_en), .port(a[7:0]), .wr(io_wr_s),
    .rd_end(io_rd_e && io_rd_port == 8'h97), .din(d_from_cpu), .dout(rdk_q),
    .ddr_busy(ddr_busy), .ddr_addr(ddr_addr), .ddr_rd(ddr_rd), .ddr_we(ddr_we),
    .ddr_din(ddr_din), .ddr_be(ddr_be), .ddr_dout(ddr_dout), .ddr_dout_ready(ddr_dout_ready));

  // Keyboard -----------------------------------------------------------------
  logic [7:0] kbd_all;
  always_comb begin
    kbd_all = 8'h00;
    for (int i = 0; i < 10; i++) kbd_all = kbd_all | kbd_matrix[i*8 +: 8];
  end
  wire [7:0] kbd_row = (a[3:0] < 4'd10) ? kbd_matrix[a[3:0]*8 +: 8] : 8'h00;
  wire [7:0] kbd_q   = ~(kbien ? kbd_all : kbd_row);

  // MDCR status (MAME p2000t_port_202f_r, mdcr_device::rdc/rda)
  wire rdc_pin = cas_fwd ? cas_rdc : cas_rda;
  wire rda_pin = cas_fwd ? cas_rda : cas_rdc;
  wire [7:0] p20_q = {~rda_pin, rdc_pin, ~cas_bet, ~cas_cip, ~cas_wen, 1'b0, ser_ready_n, ser_rxd};
  assign ser_txd = ~p10[7];

  // Data to the CPU ------------------------------------------------------------
  always_comb begin
    d_to_cpu = 8'hFF;
    if (mem) begin
      if (cob_sel) d_to_cpu = cob_q;
      else if (mon_sel) d_to_cpu = rom_q;
      else if (cart_sel) d_to_cpu = ma < cart_end ? rom_q : 8'hFF;
      else if (vram_sel) d_to_cpu = vram_q;
      else if (attr_sel) d_to_cpu = attr_q;
      else if (ram_sel) d_to_cpu = ram_q;
      else if (ext_sel) d_to_cpu = xram_q;
      else if (bnk_sel) d_to_cpu = bram_q;
    end else if (io_rd) begin
      case (a[7:4])
        4'h0: d_to_cpu = kbd_q;
        4'h2: d_to_cpu = p20_q;
        default: d_to_cpu = 8'hFF;
      endcase
      if (ctc_sel) d_to_cpu = ctc_q;
      if (fdc_sel || ctl_sel) d_to_cpu = fdc_q;
      if (coboard_en && a[7:0] == 8'h97) d_to_cpu = rdk_q;
    end else if (iack && disk_en) d_to_cpu = ctc_vec;
  end

  assign dbg_a      = a;
  assign dbg_di     = d_to_cpu;
  assign dbg_do     = d_from_cpu;
  assign dbg_m1_n   = m1_n;
  assign dbg_mreq_n = mreq_n;
  assign dbg_iorq_n = iorq_n;
  assign dbg_rd_n   = rd_n;
  assign dbg_wr_n   = wr_n;
  assign dbg_rfsh_n = rfsh_n;
  assign dbg_int_n  = irq_n;

endmodule
