//-----------------------------------------------------------------------------
// P2000T display: PAL raster, SAA5050 character generator, 40 x 24 text from
// the 2 KB video RAM at 5000-57FF (80 bytes per row: MAME p2000t.cpp
// saa5050.set_screen_size(40, 24, 80)).
//
// Timing (ce_pix = 12 MHz, two per SAA5050 dot), from the Field Support
// Manual p3-6 and p3-11/3-12 (refs/docs/service):
//   line   64 us = 768 pixels (1 MHz character clock, 64 per line): hsync
//          characters 0-4 (4.7 us here), text at character times 15-54
//          (pixels 180-659)
//   field  313 lines (only odd fields are used: a non-interlaced 50 Hz
//          picture), text on lines 49-288 (24 rows x 10 lines). The SAA5050
//          row address steps by 2 per line (ROM rows 0-9) with rounding
//          against the row above. vsync lines 0-2 (not in the manual: the
//          SAA5020 position is assumed).
//   DEW    (data entry window, SAA5020) high from the end of line 5 to the
//          end of line 22: resets the SAA5050 row address, and its rising
//          edge is the machine's 20 ms tick `irq` (gated by port 10 bit 6 in
//          rtl/p2000t.sv).
//
// Per MAME saa5050_device::screen_update: bit 7 of a code inverts the
// character's colours; on the lower half of a double-height row the codes
// of the row above are fetched.
//
// Scroll register (port 30, P2000T): bits 6-0 are the index of the first
// character displayed in each row, bit 7 = 1 disables the video (MAME
// p2000t_m.cpp comment; MAME itself ignores the register).
//-----------------------------------------------------------------------------

module p2000_video #(
  parameter FONT_HEX = "saa5050_font.hex"
) (
  input  logic        clk,
  input  logic        ce_pix,
  input  logic  [7:0] scroll,
  output logic [10:0] vram_addr,
  input  logic  [7:0] vram_q,
  output logic        irq,
  output logic        r, g, b,
  output logic        hsync, vsync, hblank, vblank
);

  localparam int H_TOTAL = 768, H_SYNC = 56, H_ACT = 180, H_LEN = 480;
  localparam int V_TOTAL = 313, V_SYNC = 3,  V_ACT = 49,  V_LEN = 240;
  localparam int DEW_ON = 6, DEW_OFF = 23;

  logic [9:0] hc = 10'd0;
  logic [8:0] vc = 9'd0;

  always_ff @(posedge clk) if (ce_pix) begin
    if (hc == H_TOTAL - 1) begin
      hc <= 10'd0;
      vc <= (vc == V_TOTAL - 1) ? 9'd0 : vc + 9'd1;
    end else hc <= hc + 10'd1;
  end

  wire v_act = vc >= V_ACT && vc < V_ACT + V_LEN;
  wire h_act = hc >= H_ACT && hc < H_ACT + H_LEN;

  // scroll register, taken at the start of each text line
  logic [7:0] scroll_f = 8'd0;

  // row bookkeeping
  logic [3:0]  rline = 4'd0;       // line within the character row
  logic [10:0] row_base = 11'd0;   // row * 80
  logic [5:0]  col = 6'd0;
  logic [3:0]  ph = 4'd0;          // pixel within the fetch cell

  // SAA5050
  logic       dew, lose, chr, rdy, bottom;
  logic [6:0] code;
  logic [11:0] cpix;
  logic [2:0] cfg_, cbg;

  saa5050 #(.FONT_HEX(FONT_HEX)) saa (
    .clk(clk), .dew(dew), .lose(lose), .chr(chr), .code(code), .ra_odd(1'b0), .ra_step2(1'b1),
    .rdy(rdy), .pix(cpix), .fg(cfg_), .bg(cbg), .bottom(bottom));

  assign dew = vc >= DEW_ON && vc < DEW_OFF;

  // fetch window: one cell ahead of the display (H_ACT - 12 .. H_ACT + 468)
  wire fetch_win = v_act && hc >= H_ACT - 12 && hc < H_ACT + H_LEN - 12;

  logic inv_f = 1'b0;               // bit 7 of the fetched code
  logic [11:0] n_pix = 12'd0;
  logic [2:0]  n_fg = 3'd0, n_bg = 3'd0;
  logic        n_inv = 1'b0;

  wire [10:0] row_eff = bottom ? row_base - 11'd80 : row_base;

  always_ff @(posedge clk) begin
    lose <= 1'b0;
    chr  <= 1'b0;
    irq  <= 1'b0;
    if (ce_pix) begin
      if (hc == 0 && vc == DEW_ON) irq <= 1'b1;

      // row counters, advanced at the end of each text line
      if (hc == H_TOTAL - 1) begin
        if (vc == V_ACT - 1) begin rline <= 4'd0; row_base <= 11'd0; end
        else if (v_act) begin
          if (rline == 4'd9) begin rline <= 4'd0; row_base <= row_base + 11'd80; end
          else rline <= rline + 4'd1;
        end
      end

      if (v_act && hc == H_ACT - 24) begin lose <= 1'b1; col <= 6'd0; scroll_f <= scroll; end

      if (fetch_win) begin
        ph <= (ph == 4'd11) ? 4'd0 : ph + 4'd1;
        if (ph == 4'd0) vram_addr <= row_eff + {5'd0, col} + {4'd0, scroll_f[6:0]};
        if (ph == 4'd1) begin code <= vram_q[6:0]; inv_f <= vram_q[7]; chr <= 1'b1; col <= col + 6'd1; end
      end else ph <= 4'd0;
    end
    if (rdy) begin n_pix <= cpix; n_fg <= cfg_; n_bg <= cbg; n_inv <= inv_f; end
  end

  // output shifter
  logic [11:0] sh = 12'd0;
  logic [2:0]  o_fg = 3'd0, o_bg = 3'd0;
  logic        o_inv = 1'b0;
  logic [2:0]  rgb = 3'd0;
  always_ff @(posedge clk) if (ce_pix) begin
    if (h_act && v_act) begin : shift
      logic [11:0] s; logic [2:0] f, bk; logic iv;
      // ph == 0: first half-dot of a character cell (the fetch counter wraps there)
      if (ph == 4'd0) begin s = n_pix; f = n_fg; bk = n_bg; iv = n_inv; end
      else begin s = sh; f = o_fg; bk = o_bg; iv = o_inv; end
      rgb <= ((s[11] ? f : bk) ^ {3{iv}}) & {3{~scroll_f[7]}};
      sh <= {s[10:0], 1'b0}; o_fg <= f; o_bg <= bk; o_inv <= iv;
    end else rgb <= 3'd0;
    hsync  <= hc < H_SYNC;
    vsync  <= vc < V_SYNC;
    hblank <= !h_act;
    vblank <= !v_act;
  end

  assign r = rgb[0];
  assign g = rgb[1];
  assign b = rgb[2];

endmodule
