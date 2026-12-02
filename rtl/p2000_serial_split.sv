//-----------------------------------------------------------------------------
// Viditel adapter for the serial port. Viditel / viewdata terminals on the
// P2000T (Viditel terminal 3.2) send at 75 baud and receive at 1200, 7 data
// bits + even parity, and drop received characters whose parity is wrong.
// Today's viewdata services and MiSTer's soft modem talk 8N1 at one speed.
// With the adapter on:
//   P2000 -> UART: each 75-baud character is decoded and sent again at the
//     UART speed with bit 7 (parity) cleared, so AT commands and 8N1
//     services see plain 7-bit characters. Return sends CR LF; the LF after
//     a CR is dropped (MidiLink would put it in front of the next AT
//     command, which then does not start with AT; viewdata uses # for
//     Return);
//   UART -> P2000: each character is decoded at the UART speed, bit 7 set to
//     even parity and sent to the P2000 at 1200 (a 64-character buffer takes
//     up a faster UART).
// Off: both lines pass straight through.
//-----------------------------------------------------------------------------

module p2000_serial_split #(
  parameter int CLK_HZ = 60000000
) (
  input  logic        clk,
  input  logic        enable,
  input  logic [31:0] baud_out,         // hps_io uart_speed (bits per second)
  input  logic        in_txd,           // from the P2000 (idle 1)
  output logic        out_txd,          // to the UART
  input  logic        in_rxd,           // from the UART (idle 1)
  output logic        out_rxd           // to the P2000
);

  localparam int DIV_75   = CLK_HZ / 75;
  localparam int DIV_1200 = CLK_HZ / 1200;

  // bit time of the OSD's UART speed (default 1200)
  logic [19:0] div_u;
  always_comb begin
    case (baud_out)
      32'd300:    div_u = 20'(CLK_HZ / 300);
      32'd2400:   div_u = 20'(CLK_HZ / 2400);
      32'd4800:   div_u = 20'(CLK_HZ / 4800);
      32'd9600:   div_u = 20'(CLK_HZ / 9600);
      32'd19200:  div_u = 20'(CLK_HZ / 19200);
      32'd38400:  div_u = 20'(CLK_HZ / 38400);
      32'd57600:  div_u = 20'(CLK_HZ / 57600);
      32'd115200: div_u = 20'(CLK_HZ / 115200);
      default:    div_u = 20'(DIV_1200);
    endcase
  end

  // ---- P2000 -> UART ---------------------------------------------------------
  logic       a_have;
  logic [7:0] a_byte;
  logic       a_line;
  logic       a_busy;

  logic       a_cr = 1'b0;               // the last character was CR
  uart_rx_8n1 a_rx (.clk(clk), .en(enable), .div(20'(DIV_75)), .rxd(in_txd), .valid(a_have), .data(a_byte));
  wire        a_lf_drop = a_cr && a_byte[6:0] == 7'h0A;
  always_ff @(posedge clk) if (a_have) a_cr <= a_byte[6:0] == 7'h0D;
  uart_tx_8n1 a_tx (.clk(clk), .en(enable), .div(div_u), .start(a_have && !a_busy && !a_lf_drop),
                    .data({1'b0, a_byte[6:0]}), .busy(a_busy), .txd(a_line));

  // ---- UART -> P2000 ---------------------------------------------------------
  logic       b_have;
  logic [7:0] b_byte;
  logic       b_line;
  logic       b_busy;
  logic [7:0] fifo [0:63];
  logic [5:0] wp = 6'd0, rp = 6'd0;
  wire        f_empty = wp == rp;
  wire  [6:0] c7 = fifo[rp][6:0];

  uart_rx_8n1 b_rx (.clk(clk), .en(enable), .div(div_u), .rxd(in_rxd), .valid(b_have), .data(b_byte));
  always_ff @(posedge clk) begin
    if (!enable) begin wp <= 6'd0; rp <= 6'd0; end
    else begin
      if (b_have && (wp + 6'd1) != rp) begin fifo[wp] <= b_byte; wp <= wp + 6'd1; end
      if (!f_empty && !b_busy) rp <= rp + 6'd1;
    end
  end
  uart_tx_8n1 b_tx (.clk(clk), .en(enable), .div(20'(DIV_1200)), .start(!f_empty && !b_busy),
                    .data({^c7, c7}), .busy(b_busy), .txd(b_line));

  assign out_txd = enable ? a_line : in_txd;
  assign out_rxd = enable ? b_line : in_rxd;

endmodule

// 8N1 receiver: valid pulses with data after a good stop bit
module uart_rx_8n1 (
  input  logic        clk,
  input  logic        en,
  input  logic [19:0] div,
  input  logic        rxd,
  output logic        valid,
  output logic [7:0]  data
);
  logic        busy = 1'b0, prev = 1'b1;
  logic [19:0] t = 20'd0;
  logic [3:0]  n = 4'd0;
  logic [7:0]  sr = 8'd0;
  always_ff @(posedge clk) begin
    valid <= 1'b0;
    prev <= rxd;
    if (!en) busy <= 1'b0;
    else if (!busy) begin
      if (prev && !rxd) begin busy <= 1'b1; t <= div >> 1; n <= 4'd0; end
    end else if (t != 0) t <= t - 20'd1;
    else begin
      t <= div - 20'd1;
      n <= n + 4'd1;
      if (n == 4'd0) begin if (rxd) busy <= 1'b0; end         // false start
      else if (n <= 4'd8) sr <= {rxd, sr[7:1]};
      else begin busy <= 1'b0; if (rxd) begin valid <= 1'b1; data <= sr; end end
    end
  end
endmodule

// 8N1 transmitter: start loads data when not busy
module uart_tx_8n1 (
  input  logic        clk,
  input  logic        en,
  input  logic [19:0] div,
  input  logic        start,
  input  logic [7:0]  data,
  output logic        busy,
  output logic        txd
);
  logic [19:0] t = 20'd0;
  logic [3:0]  n = 4'd0;
  logic [9:0]  sr = 10'h3FF;
  initial begin busy = 1'b0; txd = 1'b1; end
  always_ff @(posedge clk) begin
    if (!en) begin busy <= 1'b0; txd <= 1'b1; end
    else if (!busy) begin
      txd <= 1'b1;
      if (start) begin busy <= 1'b1; sr <= {1'b1, data, 1'b0}; n <= 4'd0; t <= 20'd0; end
    end else if (t != 0) t <= t - 20'd1;
    else if (n == 4'd10) busy <= 1'b0;
    else begin txd <= sr[0]; sr <= {1'b1, sr[9:1]}; n <= n + 4'd1; t <= div - 20'd1; end
  end
endmodule
