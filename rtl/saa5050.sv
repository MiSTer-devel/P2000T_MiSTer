//-----------------------------------------------------------------------------
// SAA5050 teletext character generator (new SystemVerilog, written for this
// core). The behaviour follows MAME's saa5050.cpp (BSD-3-Clause, Curt Coder),
// which is what MAME's p2000t driver uses: the same set-at / set-after rules,
// hold graphics, double height (with the "bottom row" toggle), flash
// (frame counter bits 5:4), conceal, separated graphics and character
// rounding on 12 half-dots per character.
//
// Character ROM: rtl/saa5050_font.hex, 128 codes x 16 rows, address
// {code[6:0], row[3:0]}, 5 bits (bit 4 = left dot). Rows 0-9 of codes 20-7F
// are the SAA5050 ROM as MAME dumps it ("saa5050", CRC32 201490f3 over the
// 96 x 10 bytes, "verified both from datasheet listing and decap").
//
// Interface (all on clk, pulses one clock wide):
//   dew         data entry window (vertical sync): resets the row address,
//               counts frames for flash
//   lose        start of a displayed line (load output shift register enable
//               going active): advances the row address, resets attributes
//   chr         a character code is presented on `code`; `pix`, `fg`, `bg`
//               are valid 3 clocks later (`rdy`)
//   ra_odd      row-address parity (interlaced field: 1 on odd fields).
//               Progressive output (ra_step2 = 1) advances the row address by
//               2 per line, so a 10-line character row shows ROM rows 0-9.
//   bottom      1 on the lower half of a double-height row: the display
//               controller then fetches the codes of the row above (MAME:
//               saa5050_device::tlc_r / screen_update)
//-----------------------------------------------------------------------------

module saa5050 #(
  parameter FONT_HEX = "saa5050_font.hex"
) (
  input  logic        clk,
  input  logic        dew,
  input  logic        lose,
  input  logic        chr,
  input  logic  [6:0] code,
  input  logic        ra_odd,
  input  logic        ra_step2,
  output logic        rdy,
  output logic [11:0] pix,         // bit 11 = leftmost half-dot
  output logic  [2:0] fg,          // {B, G, R}
  output logic  [2:0] bg,
  output logic        bottom
);

  // character ROM, two read ports (row and its rounding neighbour)
  logic [7:0] font [0:2047];        // 8 bits wide to match the hex file; bits 7:5 are 0
  initial $readmemh(FONT_HEX, font);

  localparam logic [1:0] ALNUM = 2'd0, CONTIG = 2'd1, SEPAR = 2'd2;

  // state (names as in MAME)
  logic [4:0] ra = 5'd0;
  logic [5:0] frame_count = 6'd0;
  logic [2:0] s_fg = 3'd7, s_bg = 3'd0;
  logic       graphics = 1'b0, separated = 1'b0, flash = 1'b0, hold_char = 1'b0;
  logic [6:0] held_char = 7'h20;
  logic [1:0] next_chartype = ALNUM, held_chartype = ALNUM;
  logic       dbl_height = 1'b0, dbl_prev_row = 1'b0, dbl_bottom = 1'b0;

  assign bottom = dbl_bottom;

  // pipeline
  logic       st1 = 1'b0, st2 = 1'b0;
  logic [6:0] p_data;
  logic [4:0] p_row;          // 0..19 half-line row address, or 31 = blank
  logic       p_gfx, p_sep;
  logic [2:0] p_col, p_bg;
  logic [4:0] f_a, f_b;       // font rows (5 bits each)
  logic [4:0] p_row_q;
  logic       p_gfx_q, p_sep_q;
  logic [6:0] p_data_q;
  logic [2:0] p_col_q, p_bg_q;

  function automatic logic [10:0] fa(input logic [6:0] d, input logic [4:0] r);
    return {d, r[4:1]};
  endfunction

  // the neighbour row for rounding: odd rows look down, even rows look up
  wire [4:0] nb_row = p_row[0] ? p_row + 5'd1 : p_row - 5'd1;
  wire       nb_ok  = p_row[0] ? (p_row != 5'd19) : (p_row != 5'd0);

  logic [7:0] fq_a, fq_b;
  always_ff @(posedge clk) begin
    fq_a <= font[fa(p_data, p_row)];
    fq_b <= font[fa(p_data, nb_row)];
  end

  function automatic logic [11:0] expand(input logic [4:0] c);
    return {2'b00, c[4], c[4], c[3], c[3], c[2], c[2], c[1], c[1], c[0], c[0]};
  endfunction

  function automatic logic [11:0] rounding(input logic [11:0] a, input logic [11:0] b);
    return a | ((a >> 1) & b & ~(b >> 1)) | ((a << 1) & b & ~(b << 1));
  endfunction

  function automatic logic [11:0] gfx_data(input logic [6:0] d, input logic [4:0] row, input logic sep);
    logic [11:0] c;
    logic [3:0]  r;
    r = row[4:1];
    c = 12'd0;
    case (r)
      4'd0, 4'd1: begin c = (d[0] ? 12'hFC0 : 12'h0) | (d[1] ? 12'h03F : 12'h0); if (sep) c &= 12'h3CF; end
      4'd2:       if (!sep) c = (d[0] ? 12'hFC0 : 12'h0) | (d[1] ? 12'h03F : 12'h0);
      4'd3, 4'd4, 4'd5: begin c = (d[2] ? 12'hFC0 : 12'h0) | (d[3] ? 12'h03F : 12'h0); if (sep) c &= 12'h3CF; end
      4'd6:       if (!sep) c = (d[2] ? 12'hFC0 : 12'h0) | (d[3] ? 12'h03F : 12'h0);
      4'd7, 4'd8: begin c = (d[4] ? 12'hFC0 : 12'h0) | (d[6] ? 12'h03F : 12'h0); if (sep) c &= 12'h3CF; end
      4'd9:       if (!sep) c = (d[4] ? 12'hFC0 : 12'h0) | (d[6] ? 12'h03F : 12'h0);
      default:    c = 12'd0;
    endcase
    return c;
  endfunction

  always_ff @(posedge clk) begin
    rdy <= 1'b0;
    st1 <= 1'b0;
    st2 <= st1;

    // DEW: row address before the first line, frame counter at its start
    if (dew) begin
      ra <= ra_step2 ? (5'd18 + {4'd0, ra_odd}) : 5'd19;
    end
    if (dew & ~dew_q) frame_count <= frame_count + 6'd1;

    if (lose) begin : line_start
      logic [4:0] nra;
      nra = ra + (ra_step2 ? 5'd2 : 5'd1);
      if (nra >= 5'd20) nra = nra - 5'd20;
      ra <= nra;
      if (nra == 5'd0) dbl_bottom <= dbl_bottom ? 1'b0 : dbl_prev_row;
      s_fg <= 3'd7; s_bg <= 3'd0;
      graphics <= 1'b0; separated <= 1'b0; flash <= 1'b0; hold_char <= 1'b0;
      held_char <= 7'h20; next_chartype <= ALNUM; held_chartype <= ALNUM;
      dbl_height <= 1'b0; dbl_prev_row <= 1'b0;
    end else if (chr) begin : get_char
      // get_character_data
      logic       dbl_p, flash_p, gfx_p, hold_p;
      logic [2:0] n_fg, n_bg, col;
      logic       n_gfx, n_sep, n_flash, n_hold, n_dbl, n_dprev;
      logic [1:0] n_next, curr;
      logic [6:0] d, n_held;
      logic [1:0] n_heldt;
      logic [4:0] r;

      dbl_p = dbl_height; flash_p = flash; gfx_p = graphics; hold_p = hold_char;
      n_fg = s_fg; n_bg = s_bg; n_gfx = graphics; n_sep = separated; n_flash = flash;
      n_hold = hold_char; n_dbl = dbl_height; n_dprev = dbl_prev_row; n_next = next_chartype;
      n_held = held_char; n_heldt = held_chartype;
      col  = s_fg;                       // m_prev_col
      curr = next_chartype;              // m_curr_chartype
      d = code;

      if (code < 7'h20) begin
        // process_control_character
        case (code[4:0])
          5'h01, 5'h02, 5'h03, 5'h04, 5'h05, 5'h06, 5'h07: begin
            n_gfx = 1'b0; n_fg = code[2:0]; n_next = ALNUM;
          end
          5'h08: n_flash = 1'b1;
          5'h09: n_flash = 1'b0;
          5'h0C, 5'h0D: begin n_dbl = code[0]; if (code[0]) n_dprev = 1'b1; end
          5'h11, 5'h12, 5'h13, 5'h14, 5'h15, 5'h16, 5'h17: begin
            n_gfx = 1'b1; n_fg = code[2:0]; n_next = n_sep ? SEPAR : CONTIG;
          end
          5'h18: begin n_fg = s_bg; col = s_bg; end
          5'h19: begin n_sep = 1'b0; n_next = n_gfx ? CONTIG : ALNUM; end
          5'h1A: begin n_sep = 1'b1; n_next = n_gfx ? SEPAR : ALNUM; end
          5'h1C: n_bg = 3'd0;
          5'h1D: n_bg = n_fg;
          5'h1E: n_hold = 1'b1;
          5'h1F: n_hold = 1'b0;
          default: ;
        endcase
        if (gfx_p && (hold_p || n_hold) && n_dbl == dbl_p) begin
          d = held_char;
          if (d >= 7'h40 && d < 7'h60) d = 7'h20;
          curr = held_chartype;
        end else begin
          n_held = 7'h20;
          d = 7'h20;
        end
      end else if (graphics) begin
        if (code[5]) begin n_held = code; n_heldt = curr; end
      end else begin
        n_held = 7'h20;
      end

      r = ra;
      if (dbl_p) begin
        r = {1'b0, ra[4:1]};
        if (dbl_bottom) r = r + 5'd10;
      end
      if (flash_p && frame_count[5:4] == 2'b00) d = 7'h20;
      if (dbl_bottom && !n_dbl) d = 7'h20;

      s_fg <= n_fg; s_bg <= n_bg; graphics <= n_gfx; separated <= n_sep; flash <= n_flash;
      hold_char <= n_hold; dbl_height <= n_dbl; dbl_prev_row <= n_dprev; next_chartype <= n_next;
      held_char <= n_held; held_chartype <= n_heldt;

      p_data <= d;
      p_row  <= r;
      p_gfx  <= (curr != ALNUM) && d[5];
      p_sep  <= curr == SEPAR;
      p_col  <= col;
      p_bg   <= n_bg;
      st1    <= 1'b1;
    end

    // st1: font addresses are p_data/p_row (registered above); fq_* valid on st2
    if (st1) begin
      p_row_q <= p_row; p_gfx_q <= p_gfx; p_sep_q <= p_sep; p_data_q <= p_data;
      p_col_q <= p_col; p_bg_q <= p_bg;
      nb_ok_q <= nb_ok;
    end
    if (st2) begin
      pix <= p_gfx_q ? gfx_data(p_data_q, p_row_q, p_sep_q)
                     : rounding(expand(fq_a[4:0]), nb_ok_q ? expand(fq_b[4:0]) : 12'd0);
      fg  <= p_col_q;
      bg  <= p_bg_q;
      rdy <= 1'b1;
    end
  end

  logic dew_q = 1'b0, nb_ok_q = 1'b0;
  always_ff @(posedge clk) dew_q <= dew;

endmodule
