//-----------------------------------------------------------------------------
// Z80 CTC (Z8430) on the P2000 extension board, ports 88-8B
// (docs/disk-spec.md §5). Channel inputs on the Philips board:
//   ch0 CLK/TRG = FDC INT, ch1 = /FNR (floppy not ready), ch2 = unused,
//   ch3 = the 50 Hz video tick (the keyboard interrupt moves here).
//
// Control word (D0 = 1): D7 interrupt enable, D6 counter mode, D5 prescaler
// 256 (else 16), D4 rising edge, D3 timer waits for a trigger edge, D2 a
// time constant follows, D1 software reset. D0 = 0 on channel 0 sets the
// interrupt vector base (bits 7-3). Time constant 0 means 256.
//
// Interrupts, IM 2: channel n's vector is {base[7:3], n, 0}; priority ch0 >
// ch3. A channel may request while no channel of the same or a higher
// priority is in service. The acknowledge cycle (M1 + IORQ) puts the vector
// on the bus and sets in-service; RETI (ED 4D fetched by the CPU) clears the
// highest one in service.
//-----------------------------------------------------------------------------

module p2000_ctc (
  input  logic       clk,
  input  logic       reset,
  input  logic       ce,               // CPU clock (the timer's prescaler input)

  input  logic       cs,               // port 88-8B selected
  input  logic [1:0] ch,
  input  logic       wr,               // one clock per OUT
  input  logic [7:0] din,
  output logic [7:0] dout,

  input  logic [3:0] trg,              // CLK/TRG inputs (levels)

  input  logic       iack,             // M1 + IORQ: interrupt acknowledge cycle
  output logic [7:0] vector,
  input  logic       m1_fetch,         // one clock per opcode fetch, with its byte
  input  logic [7:0] m1_data,
  output logic       int_n
);

  logic [7:0] ctrl [4];
  logic [7:0] tc   [4];
  logic [7:0] cnt  [4];
  logic [7:0] pre  [4];
  logic [3:0] run = 4'd0;              // counting
  logic [3:0] tc_next = 4'd0;          // the next write is the time constant
  logic [3:0] wait_trg = 4'd0;         // timer started by a trigger edge
  logic [3:0] ip = 4'd0, ius = 4'd0;
  logic [7:0] vbase = 8'd0;
  logic [3:0] trg_q = 4'd0;
  logic       ed = 1'b0;               // the last opcode byte was ED
  logic       iack_q = 1'b0;
  logic [1:0] ack_ch = 2'd0;

  initial for (int i = 0; i < 4; i++) begin ctrl[i] = 8'h00; tc[i] = 8'h00; cnt[i] = 8'h00; pre[i] = 8'h00; end

  // requests: channel i if pending and nothing of priority >= i in service
  logic [3:0] req;
  always_comb begin
    logic blocked;
    blocked = 1'b0;
    for (int i = 0; i < 4; i++) begin
      blocked = blocked | ius[i];
      req[i] = ip[i] && !blocked;
    end
  end
  assign int_n = req == 4'd0;

  logic [1:0] top;                     // highest-priority request
  always_comb begin
    top = 2'd3;
    for (int i = 3; i >= 0; i--) if (req[i]) top = 2'(i);
  end
  assign vector = {vbase[7:3], iack_q ? ack_ch : top, 1'b0};

  assign dout = cnt[ch];

  always_ff @(posedge clk) begin
    trg_q  <= trg;
    iack_q <= iack;
    if (iack && !iack_q) ack_ch <= top;

    if (reset) begin
      run <= 4'd0; tc_next <= 4'd0; wait_trg <= 4'd0; ip <= 4'd0; ius <= 4'd0; ed <= 1'b0;
      for (int i = 0; i < 4; i++) ctrl[i] <= 8'h00;
    end else begin
      // acknowledge: at the end of the cycle the channel goes in service
      if (!iack && iack_q) begin ius[ack_ch] <= 1'b1; ip[ack_ch] <= 1'b0; end

      // RETI
      if (m1_fetch) begin
        ed <= m1_data == 8'hED;
        if (ed && m1_data == 8'h4D) begin : reti
          logic done;
          done = 1'b0;
          for (int i = 0; i < 4; i++) if (!done && ius[i]) begin ius[i] <= 1'b0; done = 1'b1; end
        end
      end

      // counting
      for (int i = 0; i < 4; i++) begin : chan
        logic edge_in, tick;
        edge_in = ctrl[i][4] ? (trg[i] && !trg_q[i]) : (!trg[i] && trg_q[i]);
        tick = 1'b0;
        if (ctrl[i][6]) tick = run[i] && edge_in;                  // counter
        else begin                                                  // timer
          if (wait_trg[i] && edge_in) wait_trg[i] <= 1'b0;
          if (run[i] && !wait_trg[i] && ce) begin
            if (pre[i] == (ctrl[i][5] ? 8'd255 : 8'd15)) begin pre[i] <= 8'd0; tick = 1'b1; end
            else pre[i] <= pre[i] + 8'd1;
          end
        end
        if (tick) begin
          if (cnt[i] == 8'd1) begin
            cnt[i] <= tc[i];
            if (ctrl[i][7]) ip[i] <= 1'b1;
          end else cnt[i] <= cnt[i] - 8'd1;
        end
      end

      // writes
      if (cs && wr) begin
        if (tc_next[ch]) begin
          tc[ch] <= din; cnt[ch] <= din; pre[ch] <= 8'd0;
          tc_next[ch] <= 1'b0; run[ch] <= 1'b1;
          wait_trg[ch] <= !ctrl[ch][6] && ctrl[ch][3];
        end else if (din[0]) begin
          ctrl[ch] <= din;
          if (!din[7]) ip[ch] <= 1'b0;
          if (din[2]) tc_next[ch] <= 1'b1;
          if (din[1]) begin run[ch] <= 1'b0; ip[ch] <= 1'b0; end
        end else if (ch == 2'd0) vbase <= din;
      end
    end
  end

endmodule
