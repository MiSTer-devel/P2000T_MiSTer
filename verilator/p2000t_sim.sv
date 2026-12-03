// Simulation top for the P2000T core: rtl/p2000t.sv + the MDCR and keyboard
// modules, without sys/ or hps_io. clk = clk_sys (60 MHz) with the hardware
// clock enables (rtl/p2000_clocks.sv), so tape turbo works as on the MiSTer.
//
// Downloads (ioctl-like): index 0 = ROM (monitor 4 KB [+ cartridge 16 KB]),
// 1 = tape image (.cas), 2 = cartridge alone (16 KB at 1000), 3 = P2000M
// character ROM (3 KB).

module p2000t_sim (
  input               clk,
  input               reset,

  input               dl_busy,
  input               dl_wr,
  input        [7:0]  dl_index,
  input        [24:0] dl_addr,
  input        [7:0]  dl_data,

  input        [1:0]  mem_size,
  input               model_m,          // P2000M
  input               disk_en,          // extension board (CTC + FDC)
  input               coboard_en,       // CP/M co-board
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

  // keyboard matrix from the harness: bit row*8 + col, 1 = pressed (MAME KEY.0..KEY.9)
  input        [79:0] key_matrix,
  input               use_ps2,          // 1: rtl/p2000_keyboard.sv fed with ps2_key
  input               pc_layout,
  input        [10:0] ps2_key,

  input               tape_rewind,
  input               tape_eject,
  input               tape_turbo,       // OSD Tape speed = turbo
  input               tape_wprot,       // write protect
  input               ser_rxd,          // serial port (UART levels, idle 1)
  output              ser_txd,
  input               ser_split,        // Viditel 1200/75 adapter
  input        [31:0] ser_baud,
  output              turbo_active,
  output              tape_fwd,
  output              tape_rev,
  output              tape_loaded,
  output              tape_bad,
  output       [24:0] tape_pos,
  output       [24:0] tape_len,
  output       [15:0] tape_elapsed,     // the overlay's elapsed time, BCD m:ss
  output       [6:0]  tape_fill,        // the overlay's bar, 0..64
  output              tape_rec,         // a record was written (block tape_rec_blk)
  output       [6:0]  tape_rec_blk,

  output              R, G, B,
  output              HSync, VSync, HBlank, VBlank,
  output              ce_pix,
  output              beeper,

  output       [15:0] cpu_a,
  output       [7:0]  cpu_di,
  output       [7:0]  cpu_do,
  output              cpu_m1_n,
  output              cpu_mreq_n,
  output              cpu_iorq_n,
  output              cpu_rd_n,
  output              cpu_wr_n,
  output              cpu_rfsh_n,
  output              cpu_int_n,
  output              cpu_cen_p,
  output       [211:0] cpu_reg
);

  wire ce_cpu_p, ce_cpu_n, turbo_req;
  p2000_clocks clocks (.clk(clk), .turbo_req(turbo_req), .ce_cpu_p(ce_cpu_p), .ce_cpu_n(ce_cpu_n),
                       .ce_pix(ce_pix), .turbo(turbo_active));
  assign cpu_cen_p = ce_cpu_p;

  // ROM / cartridge downloads
  wire rom_dl  = dl_busy && dl_index == 8'd0;
  wire cart_dl = dl_busy && dl_index == 8'd2;
  wire tape_dl = dl_busy && dl_index == 8'd1;
  reg  [15:0] cart_end = 16'h1000;
  always @(posedge clk) begin
    if (dl_wr && rom_dl && dl_addr >= 25'h1000 && dl_addr < 25'h5000) cart_end <= dl_addr[15:0] + 16'd1;
    if (dl_wr && cart_dl && dl_addr < 25'h4000) cart_end <= dl_addr[15:0] + 16'h1001;
  end

  // MDCR
  wire cas_fwd, cas_rev, cas_wda, cas_wdc, cas_cip, cas_bet, cas_rdc, cas_rda, cas_wen;
  p2000_mdcr mdcr (
    .clk(clk), .reset(tape_rewind), .eject(tape_eject), .dl(tape_dl), .dl_wr(dl_wr && tape_dl), .dl_addr(dl_addr),
    .dl_data(dl_data), .fwd(cas_fwd), .rev(cas_rev), .wcd(cas_wdc), .wda(cas_wda), .wprot(tape_wprot),
    .turbo_osd(tape_turbo), .turbo_req(turbo_req),
    .cip(cas_cip), .bet(cas_bet), .rdc(cas_rdc), .rda(cas_rda), .wen(cas_wen),
    .h_addr(16'd0), .h_q(), .rec_done(rec_done), .rec_blk(rec_blk), .blank(),
    .loaded(tape_loaded), .bad_image(tape_bad), .moving(), .sec_tick(sec_tick), .sec_back(sec_back),
    .position(tape_pos), .length(tape_len), .total_sec(), .total_ok());
  wire sec_tick, sec_back;
  wire m_txd, m_rxd;
  p2000_serial_split split (.clk(clk), .enable(ser_split), .baud_out(ser_baud), .in_txd(m_txd), .out_txd(ser_txd),
                            .in_rxd(ser_rxd), .out_rxd(m_rxd));
  wire rec_done;
  wire [6:0] rec_blk;
  assign tape_rec = rec_done;
  assign tape_rec_blk = rec_blk;
  export "DPI-C" function sim_tape_peek;
  function int sim_tape_peek(input int a);
    return int'(mdcr.mem.mem[a[15:0]]);
  endfunction
  export "DPI-C" function sim_tape_cap;
  function int sim_tape_cap();
    return int'(mdcr.cap);
  endfunction
  export "DPI-C" function sim_tape_nblk;
  function int sim_tape_nblk();
    return int'(mdcr.nblk);
  endfunction

  // the overlay's status word (rtl/p2000_tape_overlay.sv): elapsed time only
  wire [223:0] ov_status;
  wire ov_req;
  p2000_tape_status tape_status (
    .clk(clk), .rewind(tape_dl || tape_rewind || tape_eject), .loaded(tape_loaded), .playing(1'b0),
    .fast(1'b0), .sec_tick(sec_tick), .sec_back(sec_back), .total_sec(16'd0), .total_ok(1'b0),
    .position(tape_pos), .data_start(25'd0), .data_end(tape_len), .hint_show(1'b0), .hint_len(5'd0),
    .hint_text(176'd0), .status(ov_status), .req(ov_req), .ack(ov_req));
  assign tape_elapsed = tape_status.elapsed;
  assign tape_fill = tape_status.fill;
  assign tape_fwd = cas_fwd;
  assign tape_rev = cas_rev;

  // Keyboard
  wire [79:0] ps2_matrix;
  p2000_keyboard keyboard (.clk(clk), .reset(reset), .pc_layout(pc_layout), .ps2_key(ps2_key),
                           .matrix(ps2_matrix));

  // DDR3 model for the RAM disk: 256 KB at 3000_0000. Like the real port it
  // starts with leftover data, holds waitrequest (busy) at random and returns
  // read data some 30 clocks after the read is accepted.
  wire [28:0] ddr_addr;
  wire        ddr_rd, ddr_we;
  wire [63:0] ddr_din;
  wire [7:0]  ddr_be;
  logic [63:0] ddr_dout = 64'd0;
  logic        ddr_dout_ready = 1'b0;
  logic [63:0] ddr_mem [0:32767];
  logic [5:0]  ddr_lat = 6'd0;
  logic [14:0] ddr_ra = 15'd0;
  logic [15:0] ddr_lfsr = 16'hACE1;
  wire         ddr_busy = ddr_lfsr[0] | ddr_lfsr[3];
  // page 1 (the first directory page NBIOS checks) looks like a used entry
  initial begin
    for (int i = 0; i < 32768; i++) ddr_mem[i] = {$urandom, $urandom};
    for (int i = 32; i < 64; i++) ddr_mem[i] = 64'h4141414141414100;
  end
  always_ff @(posedge clk) begin
    ddr_lfsr <= {ddr_lfsr[14:0], ddr_lfsr[15] ^ ddr_lfsr[13] ^ ddr_lfsr[12] ^ ddr_lfsr[10]};
    ddr_dout_ready <= 1'b0;
    if ((ddr_rd || ddr_we) && !ddr_busy && ddr_addr[28:15] != 14'h0C00)
      $display("ddr: address %h outside the RAM disk", ddr_addr);
    if (ddr_we && !ddr_busy) for (int i = 0; i < 8; i++) if (ddr_be[i]) ddr_mem[ddr_addr[14:0]][i*8 +: 8] <= ddr_din[i*8 +: 8];
    if (ddr_rd && !ddr_busy) begin ddr_lat <= 6'd30; ddr_ra <= ddr_addr[14:0]; end
    else if (ddr_lat != 0) begin
      ddr_lat <= ddr_lat - 6'd1;
      if (ddr_lat == 6'd1) begin ddr_dout <= ddr_mem[ddr_ra]; ddr_dout_ready <= 1'b1; end
    end
  end

  p2000t #(.FONT_HEX("../rtl/saa5050_font.hex")) machine (
    .clk(clk), .reset(reset), .ce_cpu_p(ce_cpu_p), .ce_cpu_n(ce_cpu_n), .ce_pix(ce_pix),
    .mem_size(mem_size), .model_m(model_m), .disk_en(disk_en), .coboard_en(coboard_en),
    .fd_mounted(fd_mounted), .fd_readonly(fd_readonly), .fd_size(fd_size), .fd_wprot(fd_wprot),
    .fd_lba(fd_lba), .fd_rd(fd_rd), .fd_wr(fd_wr), .fd_ack(fd_ack), .fd_buff_addr(fd_buff_addr),
    .fd_buff_dout(fd_buff_dout), .fd_buff_din(fd_buff_din), .fd_buff_wr(fd_buff_wr), .fd_busy(),
    .ddr_busy(ddr_busy), .ddr_addr(ddr_addr), .ddr_rd(ddr_rd), .ddr_we(ddr_we), .ddr_din(ddr_din),
    .ddr_be(ddr_be), .ddr_dout(ddr_dout), .ddr_dout_ready(ddr_dout_ready),
    .crom_wr(dl_wr && dl_busy && dl_index == 8'd3), .crom_addr(dl_addr[11:0]), .crom_data(dl_data),
    .rom_wr(dl_wr && (rom_dl || cart_dl)),
    .rom_addr(cart_dl ? dl_addr[14:0] + 15'h1000 : dl_addr[14:0]), .rom_data(dl_data),
    .cart_end(cart_end),
    .kbd_matrix(use_ps2 ? ps2_matrix : key_matrix),
    .cas_fwd(cas_fwd), .cas_rev(cas_rev), .cas_wda(cas_wda), .cas_wdc(cas_wdc),
    .cas_cip(cas_cip), .cas_bet(cas_bet), .cas_wen(cas_wen),
    .ser_txd(m_txd), .ser_rxd(m_rxd), .ser_ready_n(1'b0), .cas_rdc(cas_rdc), .cas_rda(cas_rda),
    .beeper(beeper),
    .vid_r(R), .vid_g(G), .vid_b(B), .hsync(HSync), .vsync(VSync), .hblank(HBlank), .vblank(VBlank),
    .dbg_a(cpu_a), .dbg_di(cpu_di), .dbg_do(cpu_do), .dbg_m1_n(cpu_m1_n), .dbg_mreq_n(cpu_mreq_n),
    .dbg_iorq_n(cpu_iorq_n), .dbg_rd_n(cpu_rd_n), .dbg_wr_n(cpu_wr_n), .dbg_rfsh_n(cpu_rfsh_n),
    .dbg_int_n(cpu_int_n), .dbg_reg(cpu_reg));

  // harness access to the machine's memories (DPI)
  export "DPI-C" function sim_peek;
  function int sim_peek(input int a);
    if (a >= 32'hE000) return int'(machine.bram[{machine.bank, a[12:0]}]);
    if (a >= 32'hA000) return int'(machine.xram[a[13:0] - 14'h2000]);
    if (a >= 32'h6000) return int'(machine.ram[a[13:0] - 14'h2000]);
    if (a >= 32'h5000 && a < 32'h5800) return int'(machine.vram.mem[a[10:0]]);
    if (a >= 32'h5800 && a < 32'h6000) return int'(machine.aram.mem[a[10:0]]);
    if (a < 32'h5000) return int'(machine.rom[a[14:0]]);
    return 255;
  endfunction

endmodule
