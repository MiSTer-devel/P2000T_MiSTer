//-----------------------------------------------------------------------------
// P2000T clock enables from clk_sys = 60 MHz.
//
// The real machine: Z80 at 2.5 MHz, SAA5050 dot clock 6 MHz (MAME p2000t.cpp:
// Z80 2500000, SAA5050 6000000). 60 MHz is the smallest clock that both divide
// and that is >= 4x the 12 MHz half-dot pixel rate used for character
// rounding (video-standard: CLK_VIDEO = clk_sys = 5x ce_pix).
//
//   ce_cpu_p / ce_cpu_n  Z80 T-state phases: /24 = 2.5 MHz, or /4 = 15 MHz
//                        (6x) while the tape deck runs with turbo requested
//                        (tape-standard rules 6, 9: 60 / (2.5 x 6) = 4, an
//                        exact divide; p and n stay two clocks apart). The
//                        spacing changes only at a T-state boundary.
//   ce_pix               12 MHz (SAA5050 half dots), never sped up
//-----------------------------------------------------------------------------

module p2000_clocks (
  input        clk,
  input        turbo_req,
  output reg   ce_cpu_p = 1'b0,
  output reg   ce_cpu_n = 1'b0,
  output reg   ce_pix = 1'b0,
  output reg   turbo = 1'b0      // spacing in use for the current T-state
);

  reg [2:0] d5 = 3'd0;
  always @(posedge clk) begin
    d5     <= (d5 == 3'd4) ? 3'd0 : d5 + 3'd1;
    ce_pix <= d5 == 3'd0;
  end

  reg [4:0] cpu_div = 5'd0;
  always @(posedge clk) begin
    ce_cpu_p <= 1'b0;
    ce_cpu_n <= 1'b0;
    if (cpu_div == 5'd0) begin
      ce_cpu_p <= 1'b1;
      turbo    <= turbo_req;
      cpu_div  <= turbo_req ? 5'd3 : 5'd23;
    end else begin
      cpu_div <= cpu_div - 5'd1;
      if (cpu_div == (turbo ? 5'd2 : 5'd12)) ce_cpu_n <= 1'b1;
    end
  end

endmodule
