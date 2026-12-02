//-----------------------------------------------------------------------------
// P2000T keyboard: PS/2 (hps_io ps2_key) -> the 10 x 8 matrix of ports 00-09,
// 1 = pressed. Matrix = MAME p2000t.cpp INPUT_PORTS KEY.0-KEY.9 (bit = column).
//
// Two layouts (P3 Input "Keyboard"):
//   PC (pc_layout = 1, default): keys type what is printed on a US PC
//     keyboard. Symbols that sit elsewhere on the P2000 are sent to the P2000
//     key that has them, with the P2000 Shift forced on or off as needed
//     ('"' = Shift + 2, '=' = Shift + 0, '+' = Shift + ';', '*' = Shift + ':',
//     '^' = Shift + '@' ...). '_', '{', '}', '|', '~' have no P2000 key.
//   Positional (pc_layout = 0): by position, as MAME maps it.
// Both: Esc = CODE, End = CLRLN, Tab, arrows, the numeric keypad (keypad
// Enter = keypad ',', keypad . = 00), keypad * and /.
// F1 = ZOEK, F2 = START, F3 = STOP (both layouts): the cassette functions,
//   on the P2000 Shift + keypad 1 / 3 / ',' (keypad Enter here), which still
//   work too. Ghosthunt starts with START.
// Caps Lock: PC layout - a PC Caps Lock, kept here: each press toggles it,
//   letters are shifted (Shift + letter gives lowercase), the keyboard's Caps
//   LED shows it. The P2000 SHIFT LOCK is not used (on the P2000 it shifts
//   every key and only Shift releases it; monitor 600Fh bit 2).
//   Positional - the P2000 SHIFT LOCK key.
// PC layout extras: '[' = the 1/4 3/4 key, ']' = the right/left arrow key,
// '`' = the < > key.
//
// The matrix is the set of keys held now (a count per matrix position), so
// it only needs the machine to scan within the time a key is held. The P2000
// Shift seen by the machine is the PC Shift, or the override of the most
// recently pressed key while it is held.
//
// The monitor's keyscan (0038, handle_key) decodes the key rows first and
// reads the Shift row afterwards, so a key that appears in the same 20 ms
// scan as its Shift is taken unshifted first and shifted on the next scan
// (two characters). A typist presses Shift first; here PS/2 events are
// queued and applied in order: a press reaches the matrix once the Shift it
// needs has been stable for 40 ms (two scans), stays at least 40 ms, and
// each release is followed by 30 ms with the key up.
//-----------------------------------------------------------------------------

module p2000_keyboard #(
  parameter int CLK_HZ = 60000000
) (
  input         clk,
  input         reset,
  input         pc_layout,
  input  [10:0] ps2_key,
  output [79:0] matrix,         // bit row*8 + col, 1 = pressed
  output reg    caps = 1'b0     // PC layout Caps Lock state (keyboard LED)
);

  wire       ev_raw = ps2_key[10];
  reg        stb_q = 1'b0;
  wire       ev    = stb_q ^ ev_raw;
  wire [8:0] code  = ps2_key[8:0];
  wire       down  = ps2_key[9];

  reg lshift = 1'b0, rshift = 1'b0;
  wire pc_shift = lshift | rshift;

  localparam [6:0] NONE = 7'h7F;
  function automatic [6:0] P(input [3:0] r, input [2:0] c); P = {r, c}; endfunction

  // keys in the same place in both layouts
  function automatic [6:0] common_pos(input [8:0] c);
    case (c)
      9'h16B: common_pos = P(0, 0);          // Left
      9'h175: common_pos = P(0, 2);          // Up
      9'h00D: common_pos = P(1, 0);          // Tab
      9'h15A: common_pos = P(2, 0);          // keypad Enter = keypad ','
      9'h029: common_pos = P(2, 1);          // Space
      9'h071: common_pos = P(2, 2);          // keypad . = 00
      9'h070: common_pos = P(2, 3);          // keypad 0
      9'h172: common_pos = P(2, 5);          // Down
      9'h174: common_pos = P(2, 7);          // Right
      9'h058: common_pos = P(3, 0);          // Caps Lock = SHIFT LOCK
      9'h076: common_pos = P(4, 0);          // Esc = CODE
      9'h169: common_pos = P(5, 0);          // End = CLRLN
      9'h07C: common_pos = P(5, 2);          // keypad *
      9'h14A: common_pos = P(5, 3);          // keypad /
      9'h066: common_pos = P(5, 4);          // Backspace
      9'h07D: common_pos = P(6, 0);          // keypad 9
      9'h075: common_pos = P(6, 2);          // keypad 8
      9'h06C: common_pos = P(6, 3);          // keypad 7
      9'h05A: common_pos = P(6, 4);          // Enter
      9'h07A: common_pos = P(7, 0);          // keypad 3
      9'h072: common_pos = P(7, 2);          // keypad 2
      9'h069: common_pos = P(7, 3);          // keypad 1
      9'h074: common_pos = P(8, 0);          // keypad 6
      9'h073: common_pos = P(8, 2);          // keypad 5
      9'h06B: common_pos = P(8, 3);          // keypad 4
      // letters
      9'h015: common_pos = P(0, 3);  9'h033: common_pos = P(1, 1);  9'h01A: common_pos = P(1, 2);
      9'h01B: common_pos = P(1, 3);  9'h023: common_pos = P(1, 4);  9'h034: common_pos = P(1, 5);
      9'h03B: common_pos = P(1, 6);  9'h02B: common_pos = P(1, 7);  9'h031: common_pos = P(3, 1);
      9'h022: common_pos = P(3, 3);  9'h021: common_pos = P(3, 4);  9'h032: common_pos = P(3, 5);
      9'h03A: common_pos = P(3, 6);  9'h02A: common_pos = P(3, 7);  9'h035: common_pos = P(4, 1);
      9'h01C: common_pos = P(4, 2);  9'h01D: common_pos = P(4, 3);  9'h024: common_pos = P(4, 4);
      9'h02C: common_pos = P(4, 5);  9'h03C: common_pos = P(4, 6);  9'h02D: common_pos = P(4, 7);
      9'h044: common_pos = P(6, 1);  9'h04D: common_pos = P(6, 5);  9'h042: common_pos = P(7, 6);
      9'h04B: common_pos = P(8, 1);  9'h043: common_pos = P(8, 6);
      default: common_pos = NONE;
    endcase
  endfunction

  // positional: MAME's KEYCODE mapping
  function automatic [6:0] pos_map(input [8:0] c);
    case (c)
      9'h036: pos_map = P(0, 1);  9'h026: pos_map = P(0, 4);  9'h02E: pos_map = P(0, 5);  // 6 3 5
      9'h03D: pos_map = P(0, 6);  9'h025: pos_map = P(0, 7);                             // 7 4
      9'h05D: pos_map = P(2, 4);  9'h041: pos_map = P(2, 6);                             // \ = #, ','
      9'h00E: pos_map = P(3, 2);                                                         // ` = < >
      9'h046: pos_map = P(5, 1);  9'h045: pos_map = P(5, 5);  9'h016: pos_map = P(5, 6);  // 9 0 1
      9'h04E: pos_map = P(5, 7);                                                         // -
      9'h03E: pos_map = P(6, 6);  9'h054: pos_map = P(6, 7);                             // 8, [ = @
      9'h049: pos_map = P(7, 1);  9'h05B: pos_map = P(7, 4);  9'h04A: pos_map = P(7, 5);  // . ] /
      9'h01E: pos_map = P(7, 7);                                                         // 2
      9'h055: pos_map = P(8, 4);  9'h04C: pos_map = P(8, 5);  9'h052: pos_map = P(8, 7);  // = ; '
      default: pos_map = common_pos(c);
    endcase
  endfunction

  // PC layout: {pos, sh} for a key with PC Shift state s.
  // sh: 0 = follow the PC Shift, 2 = P2000 Shift off, 3 = P2000 Shift on
  function automatic [8:0] pc_map(input [8:0] c, input s);
    case (c)
      9'h016: pc_map = s ? {P(5, 6), 2'd3} : {P(5, 6), 2'd2};   // 1 !
      9'h01E: pc_map = s ? {P(6, 7), 2'd2} : {P(7, 7), 2'd2};   // 2 @
      9'h026: pc_map = s ? {P(2, 4), 2'd2} : {P(0, 4), 2'd2};   // 3 #
      9'h025: pc_map = s ? {P(0, 7), 2'd3} : {P(0, 7), 2'd2};   // 4 $
      9'h02E: pc_map = s ? {P(0, 5), 2'd3} : {P(0, 5), 2'd2};   // 5 %
      9'h036: pc_map = s ? {P(6, 7), 2'd3} : {P(0, 1), 2'd2};   // 6 ^
      9'h03D: pc_map = s ? {P(0, 1), 2'd3} : {P(0, 6), 2'd2};   // 7 &
      9'h03E: pc_map = s ? {P(8, 7), 2'd3} : {P(6, 6), 2'd2};   // 8 *
      9'h046: pc_map = s ? {P(6, 6), 2'd3} : {P(5, 1), 2'd2};   // 9 (
      9'h045: pc_map = s ? {P(5, 1), 2'd3} : {P(5, 5), 2'd2};   // 0 )
      9'h04E: pc_map = s ? {NONE, 2'd0}    : {P(5, 7), 2'd2};   // - _
      9'h055: pc_map = s ? {P(8, 5), 2'd3} : {P(5, 5), 2'd3};   // = +
      9'h054: pc_map = {P(8, 4), 2'd0};                          // [ = 1/4 3/4
      9'h05B: pc_map = {P(7, 4), 2'd0};                          // ] = right/left arrow
      9'h05D: pc_map = {NONE, 2'd0};                             // \ |
      9'h04C: pc_map = s ? {P(8, 7), 2'd2} : {P(8, 5), 2'd2};   // ; :
      9'h052: pc_map = s ? {P(7, 7), 2'd3} : {P(0, 6), 2'd3};   // ' "
      9'h041: pc_map = s ? {P(3, 2), 2'd2} : {P(2, 6), 2'd2};   // , <
      9'h049: pc_map = s ? {P(3, 2), 2'd3} : {P(7, 1), 2'd2};   // . >
      9'h04A: pc_map = s ? {P(7, 5), 2'd3} : {P(7, 5), 2'd2};   // / ?
      9'h00E: pc_map = {P(3, 2), 2'd0};                          // ` = < >
      default: pc_map = {common_pos(c), 2'd0};
    endcase
  endfunction

  // PS/2 events go into a queue that is applied in order with minimum
  // spacing, so fast typing (a KVM sends 30 ms presses 50 ms apart) and
  // repeated keys are never merged or lost:
  //   a press waits until the P2000 Shift it needs has been stable for
  //   DELAY, then is held at least HOLD; after a release the next event
  //   waits GAP. Each PS/2 code remembers the matrix position it pressed,
  //   so its release frees that position even if Shift changed meanwhile.
  localparam int DELAY = CLK_HZ / 25;   // 40 ms: Shift before key (2 scans)
  localparam int HOLD  = CLK_HZ / 25;   // 40 ms: key down (>= 1 scan)
  localparam int GAP   = CLK_HZ / 33;   // 30 ms: key up (>= 1 scan)
  localparam [6:0] SHIFT_EV = 7'h7E;

  reg  [6:0] held_pos [0:511];
  reg  [1:0] cnt [0:79];
  // letters (in common_pos): Caps Lock shifts them in the PC layout
  function automatic is_letter(input [8:0] c);
    case (c)
      9'h015, 9'h033, 9'h01A, 9'h01B, 9'h023, 9'h034, 9'h03B, 9'h02B, 9'h031,
      9'h022, 9'h021, 9'h032, 9'h03A, 9'h02A, 9'h035, 9'h01C, 9'h01D, 9'h024,
      9'h02C, 9'h03C, 9'h02D, 9'h044, 9'h04D, 9'h042, 9'h04B, 9'h043: is_letter = 1'b1;
      default: is_letter = 1'b0;
    endcase
  endfunction

  // F1-F3: the keypad key with the P2000 Shift forced on
  function automatic [8:0] fkey_map(input [8:0] c);
    case (c)
      9'h005:  fkey_map = {P(7, 3), 2'd3};   // F1 = ZOEK  (Shift + keypad 1)
      9'h006:  fkey_map = {P(7, 0), 2'd3};   // F2 = START (Shift + keypad 3)
      9'h004:  fkey_map = {P(2, 0), 2'd3};   // F3 = STOP  (Shift + keypad ',')
      default: fkey_map = {NONE, 2'd0};
    endcase
  endfunction
  wire [8:0] fk = fkey_map(code);

  wire [8:0] map_now = fk[8:2] != NONE ? fk :
                       !pc_layout ? {pos_map(code), 2'd0} :
                       (caps && is_letter(code)) ? {common_pos(code), pc_shift ? 2'd2 : 2'd3} :
                       pc_map(code, pc_shift);
  wire       is_shift = code == 9'h012 || code == 9'h059;
  wire       is_caps  = pc_layout && code == 9'h058;
  reg        caps_held = 1'b0;          // PS/2 repeats a held key's make code

  integer i;
  initial begin
    for (i = 0; i < 80; i = i + 1) cnt[i] = 2'd0;
    for (i = 0; i < 512; i = i + 1) held_pos[i] = NONE;
  end

  function automatic [6:0] idx(input [6:0] p); idx = p[6:3] * 7'd8 + {4'd0, p[2:0]}; endfunction
  function automatic ok(input [6:0] p); ok = p != NONE && p < 7'h50; endfunction

  // event pipeline (held_pos read), then the queue {down, shift mode, pos}
  reg        e1 = 1'b0, e2 = 1'b0;
  reg  [8:0] e1_code, e2_code;
  reg        e1_down, e2_down;
  reg  [8:0] e1_map, e2_map;
  reg  [6:0] e2_held;

  reg  [9:0] q [0:63];
  reg  [5:0] wp = 6'd0, rp = 6'd0;
  wire       q_full  = (wp + 6'd1) == rp;
  wire       q_empty = wp == rp;

  // applying side
  reg        sh_q = 1'b0;               // PC Shift as reached in the queue
  reg  [1:0] shf = 2'd0;                // override of the last pressed key
  reg  [6:0] shf_pos = NONE;
  wire       vis = shf[1] ? shf[0] : sh_q;   // the P2000 Shift
  reg        vis_q = 1'b0;
  reg [23:0] sht = 24'd0;               // time left until Shift is stable
  reg [23:0] wt  = 24'd0;               // time left before the next event
  reg        pk = 1'b0;                 // a press waiting for Shift
  reg  [6:0] pk_pos;

  always @(posedge clk) begin : run
    reg       push;
    reg [9:0] pd;
    push = 1'b0; pd = 10'd0;

    stb_q <= ev_raw;

    // input side
    e1 <= ev && !is_shift && !is_caps && !reset;
    if (ev && is_caps && !reset) begin
      caps_held <= down;
      if (down && !caps_held) caps <= !caps;
    end
    if (!pc_layout) caps <= 1'b0;
    e1_code <= code; e1_down <= down; e1_map <= map_now;
    e2 <= e1; e2_code <= e1_code; e2_down <= e1_down; e2_map <= e1_map;
    e2_held <= held_pos[e1_code];

    if (ev && is_shift && !reset) begin : shift_ev
      reg nsh;
      nsh = (code == 9'h012) ? (down | rshift) : (down | lshift);
      if (code == 9'h012) lshift <= down; else rshift <= down;
      if (nsh != pc_shift) begin push = 1'b1; pd = {nsh, 2'd0, SHIFT_EV}; end
    end
    if (e2) begin
      if (e2_down) begin
        if (e2_held == NONE && ok(e2_map[8:2])) begin
          held_pos[e2_code] <= e2_map[8:2];
          push = 1'b1; pd = {1'b1, e2_map[1:0], e2_map[8:2]};
        end
      end else if (e2_held != NONE) begin
        held_pos[e2_code] <= NONE;
        push = 1'b1; pd = {1'b0, 2'd0, e2_held};
      end
    end
    if (push && !q_full) begin q[wp] <= pd; wp <= wp + 6'd1; end

    // applying side
    if (vis != vis_q) begin vis_q <= vis; sht <= DELAY[23:0]; end
    else if (sht != 0) sht <= sht - 24'd1;
    if (wt != 0) wt <= wt - 24'd1;

    if (pk) begin
      if (sht == 0 && vis == vis_q) begin
        if (cnt[idx(pk_pos)] != 2'd3) cnt[idx(pk_pos)] <= cnt[idx(pk_pos)] + 2'd1;
        pk <= 1'b0; wt <= HOLD[23:0];
      end
    end else if (wt == 0 && !q_empty) begin : pop
      reg [9:0] e;
      e = q[rp];
      rp <= rp + 6'd1;
      if (e[6:0] == SHIFT_EV) sh_q <= e[9];
      else if (e[9]) begin
        shf <= e[8:7]; shf_pos <= e[6:0];
        pk <= 1'b1; pk_pos <= e[6:0];
      end else begin
        if (cnt[idx(e[6:0])] != 2'd0) cnt[idx(e[6:0])] <= cnt[idx(e[6:0])] - 2'd1;
        if (e[6:0] == shf_pos) begin shf <= 2'd0; shf_pos <= NONE; end
        wt <= GAP[23:0];
      end
    end

    if (reset) begin
      lshift <= 1'b0; rshift <= 1'b0; sh_q <= 1'b0; shf <= 2'd0; shf_pos <= NONE;
      wp <= 6'd0; rp <= 6'd0; pk <= 1'b0; wt <= 24'd0;
      for (i = 0; i < 80; i = i + 1) cnt[i] <= 2'd0;
    end
  end

  genvar k;
  generate
    for (k = 0; k < 80; k = k + 1) begin : m
      if (k == 72) assign matrix[k] = vis;                   // KEY.9 bit 0: left Shift
      else if (k > 72) assign matrix[k] = 1'b0;              // KEY.9 1-7 (right Shift: same signal)
      else assign matrix[k] = cnt[k] != 2'd0;
    end
  endgenerate

endmodule
