//-----------------------------------------------------------------------------
// P2000M display: 80 x 24 monochrome text, 8 x 12 cells, 12 MHz dots
// (docs/p2000m-spec.md §2; Field Support Manual §3.2.2-3.2.4).
//
//   line   96 characters = 768 dots = 64 us; text at characters 6-85
//          (dots 48-687, 640 pixels)
//   frame  26 rows of 12 lines = 312 lines (50.1 Hz, non-interlaced); text
//          in hardware rows 1-24 (lines 12-299). Video RAM row n is shown in
//          hardware row n+1.
//   sync   the real HSYNC (characters 92-16) and VSYNC (row 24) overlap the
//          picture; here they are moved into blanking: hsync dots 704-751,
//          vsync lines 302-304.
//   irq    R2425: a pulse at the start of hardware row 24 (every 20 ms), into
//          the machine's KBIEN latch like the T's DEW.
//
// Character byte (5000-57FF): bits 6-0 code, bit 7 = cursor (blinking
// underline). Attribute nibble (5800-5FFF, same offset): bit 0 graphic
// (selects ROM codes 80-FF), bit 1 underline, bit 2 blink, bit 3 inverse.
// Character ROM (boot2.rom, 3 KB): byte line * 256 + {graphic, code} for
// lines 0-11, MSB = leftmost dot (ifilot p2000m-emulator charrom upper +
// lower files concatenated).
//
// Mixer (FSM §3.2.4): on the underline line the dots are set when underline
// or cursor; when the blink phase is off, blink cells and the cursor line
// are blanked; inverse inverts; outside the text area the output is 0.
//-----------------------------------------------------------------------------

module p2000m_video #(
  parameter int UL_LINE = 9             // FSM: line 9 (ifilot / MAME draw it on 10)
) (
  input  logic        clk,
  input  logic        ce_pix,           // 12 MHz

  output logic [10:0] vram_addr,        // character and attribute RAM (same offset)
  input  logic  [7:0] vram_q,
  input  logic  [3:0] attr_q,

  // character ROM download (3 KB)
  input  logic        crom_wr,
  input  logic [11:0] crom_addr,
  input  logic  [7:0] crom_data,

  output logic        line11,           // the refresh line: CPU waits for video RAM
  output logic        irq,
  output logic        pix,
  output logic        hsync, vsync, hblank, vblank
);

  localparam int H_TOTAL = 768, H_ACT = 48, H_END = 688, HS_ON = 704, HS_OFF = 752;
  localparam int V_TOTAL = 312, V_ACT = 12, V_END = 300, VS_ON = 302, VS_OFF = 305;

  logic [9:0] hc = 10'd0;
  logic [8:0] vc = 9'd0;
  logic [3:0] ln = 4'd0;                // line within the row, 0-11
  logic [4:0] row = 5'd0;               // hardware row, 0-25
  logic [10:0] row_base = 11'd0;        // (row - 1) * 80
  logic [5:0] frames = 6'd0;
  logic       blink_on = 1'b1;          // 25 frames on, 25 off

  always_ff @(posedge clk) if (ce_pix) begin
    if (hc == H_TOTAL - 1) begin
      hc <= 10'd0;
      if (vc == V_TOTAL - 1) begin
        vc <= 9'd0; ln <= 4'd0; row <= 5'd0;
        if (frames == 6'd24) begin frames <= 6'd0; blink_on <= !blink_on; end
        else frames <= frames + 6'd1;
      end else begin
        vc <= vc + 9'd1;
        if (ln == 4'd11) begin
          ln <= 4'd0; row <= row + 5'd1;
          row_base <= row == 5'd0 ? 11'd0 : row_base + 11'd80;
        end else ln <= ln + 4'd1;
      end
    end else hc <= hc + 10'd1;
  end

  wire v_act = vc >= V_ACT && vc < V_END;
  wire h_act = hc >= H_ACT && hc < H_END;
  assign line11 = ln == 4'd11;

  // character ROM
  logic [7:0] crom [0:4095];
  logic [7:0] crom_q;
  always_ff @(posedge clk) if (crom_wr) crom[crom_addr] <= crom_data;

  // fetch: character k (displayed from dot 48 + 8k) is fetched at dot
  // 40 + 8k (address), its RAM data is ready two clocks later and its ROM
  // byte one clock after that; the cell is latched at the next ce_pix.
  wire [9:0] hf    = hc - 10'd40;       // 0 at the first fetch
  wire       f_win = v_act && hc >= 10'd40 && hc < 10'd680;
  wire [6:0] col   = hf[9:3];
  always_ff @(posedge clk) if (ce_pix && f_win && hf[2:0] == 3'd0) vram_addr <= row_base + {4'd0, col};
  always_ff @(posedge clk) crom_q <= crom[{ln, attr_q[0], vram_q[6:0]}];

  logic [7:0] n_dots = 8'd0;
  logic       n_ul = 1'b0, n_bl = 1'b0, n_inv = 1'b0, n_cur = 1'b0;
  always_ff @(posedge clk) if (ce_pix && f_win && hf[2:0] == 3'd1) begin
    n_dots <= crom_q;
    n_ul   <= attr_q[1];
    n_bl   <= attr_q[2];
    n_inv  <= attr_q[3];
    n_cur  <= vram_q[7];
  end

  // output: the cell is mixed when loaded at its first dot, then shifted
  logic [7:0] sh = 8'd0;
  always_ff @(posedge clk) begin
    irq <= 1'b0;
    if (ce_pix) begin
      if (hc == 0 && vc == 9'd288) irq <= 1'b1;
      if (h_act && v_act) begin : shift
        logic [7:0] s;
        if (hc[2:0] == 3'd0) begin
          s = n_dots;
          if (ln == 4'(UL_LINE) && (n_ul || n_cur)) s = 8'hFF;
          if (!blink_on && (n_bl || (n_cur && ln == 4'(UL_LINE)))) s = 8'h00;
          if (n_inv) s = ~s;
        end else s = sh;
        pix <= s[7];
        sh  <= {s[6:0], 1'b0};
      end else pix <= 1'b0;
      hsync  <= hc >= HS_ON && hc < HS_OFF;
      vsync  <= vc >= VS_ON && vc < VS_OFF;
      hblank <= !h_act;
      vblank <= !v_act;
    end
  end

endmodule
