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
//           5800-5FFF  nothing (T&M p103), reads FF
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
//           30-3F out  scroll register (rtl/p2000_video.sv)
//           50-5F out  b0 beeper
//           70-7F out  DISAS (P2000M only): ignored
//           88-8B      CTC (extension board): absent, so the monitor's
//                      initkey test finds no CTC and stays in IM 1
//           94    out  RAM bank (80 KB)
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

  input               rom_wr,         // monitor ROM (0-0FFF) + cartridge (1000-4FFF)
  input        [14:0] rom_addr,
  input        [7:0]  rom_data,
  input        [15:0] cart_end,       // end of the loaded cartridge (1000 = none): reads above it are FF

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

  wire mon_sel  = a[15:12] == 4'h0;
  wire cart_sel = a[15:12] >= 4'h1 && a[15:12] <= 4'h4;
  wire vram_sel = a[15:11] == 5'b01010;                  // 5000-57FF
  wire ram_sel  = a[15:13] == 3'b011 || a[15:13] == 3'b100;  // 6000-9FFF
  wire ext_sel  = (a[15:13] == 3'b101 || a[15:13] == 3'b110) && mem_size != 2'd0;  // A000-DFFF
  wire bnk_sel  = a[15:13] == 3'b111 && mem_size[1];       // E000-FFFF

  // ROM: monitor + cartridge (20 KB) ---------------------------------------
  reg  [7:0] rom [0:20479];
  reg  [7:0] rom_q;
  always @(posedge clk) begin
    if (rom_wr && rom_addr < 15'd20480) rom[rom_addr] <= rom_data;
    rom_q <= rom[a[14:0] < 15'd20480 ? a[14:0] : 15'd0];
  end

  // video RAM (dual port: CPU / video) -------------------------------------
  reg  [7:0] vram [0:2047];
  reg  [7:0] vram_q, vram_vq;
  wire [10:0] vram_va;
  always @(posedge clk) begin
    if (mem_w & vram_sel) vram[a[10:0]] <= d_from_cpu;
    vram_q <= vram[a[10:0]];
  end
  always @(posedge clk) vram_vq <= vram[vram_va];

  // RAM 16 KB + extension 16 KB + 6 x 8 KB banks ---------------------------
  reg  [7:0] ram [0:16383];
  reg  [7:0] ram_q;
  wire [13:0] ram_a = a[13:0] - 14'h2000;              // 6000-9FFF -> 0000-3FFF
  always @(posedge clk) begin
    if (mem_w & ram_sel) ram[ram_a] <= d_from_cpu;
    ram_q <= ram[ram_a];
  end
  reg  [7:0] xram [0:16383];
  reg  [7:0] xram_q;
  wire [13:0] xram_a = a[13:0] - 14'h2000;             // A000-DFFF -> 0000-3FFF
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
  wire vid_irq;
  p2000_video #(.FONT_HEX(FONT_HEX)) video (
    .clk(clk), .ce_pix(ce_pix), .scroll(p30), .vram_addr(vram_va), .vram_q(vram_vq),
    .irq(vid_irq), .r(vid_r), .g(vid_g), .b(vid_b),
    .hsync(hsync), .vsync(vsync), .hblank(hblank), .vblank(vblank));

  // Interrupt latch: set by the 20 ms tick while KBIEN = 1, cleared by KBIEN = 0
  reg int_ff = 1'b0;
  always @(posedge clk) begin
    if (reset || !kbien) int_ff <= 1'b0;
    else if (vid_irq) int_ff <= 1'b1;
  end
  assign irq_n = ~int_ff;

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
      if (mon_sel) d_to_cpu = rom_q;
      else if (cart_sel) d_to_cpu = a < cart_end ? rom_q : 8'hFF;
      else if (vram_sel) d_to_cpu = vram_q;
      else if (ram_sel) d_to_cpu = ram_q;
      else if (ext_sel) d_to_cpu = xram_q;
      else if (bnk_sel) d_to_cpu = bram_q;
    end else if (io_rd) begin
      case (a[7:4])
        4'h0: d_to_cpu = kbd_q;
        4'h2: d_to_cpu = p20_q;
        default: d_to_cpu = 8'hFF;
      endcase
    end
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
