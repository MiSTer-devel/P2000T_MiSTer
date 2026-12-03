//-----------------------------------------------------------------------------
// MultiWare RAM disk, 256 KB, ports 95-97 (with the CP/M co-board; used by
// F. Nater's NBIOS / P2DOS cartridge). From ifilot p2000m-emulator
// src/core/p2000_machine.cpp:
//   OUT 95  bank: bits 7-6 select the 64 KB quarter
//   OUT 96  page (256 bytes) within it; the byte offset returns to 0
//   97      data, in or out; each access advances the offset (8 bits)
//   byte address = {bank[7:6], page, offset}
//
// The bytes live in the DDR3 (byte address 3000_0000 + n, the region MiSTer
// cores use for their own data). The CPU is slow next to the DDR3: each
// write is posted, and the byte at the current address is fetched ahead so
// that IN (97h) finds it ready.
//
// When the board is switched on (the core loads, or the co-board is turned on
// in the OSD) the 256 KB is filled with E5: an empty, formatted RAM disk. NBIOS
// formats only directory pages that do not already look valid, so leftover
// DDR3 contents would otherwise show up as a corrupt directory. A reset keeps
// the contents, as on the real card.
//-----------------------------------------------------------------------------

module p2000_ramdisk (
  input  logic        clk,
  input  logic        en,              // co-board installed
  input  logic [7:0]  port,            // I/O address A7-A0
  input  logic        wr,              // one clock per OUT
  input  logic        rd_end,          // one clock after each IN of port 97
  input  logic [7:0]  din,
  output logic [7:0]  dout,            // the byte at the current address

  // DDR3 (Avalon, 64-bit words)
  input  logic        ddr_busy,
  output logic [28:0] ddr_addr,
  output logic        ddr_rd,
  output logic        ddr_we,
  output logic [63:0] ddr_din,
  output logic [7:0]  ddr_be,
  input  logic [63:0] ddr_dout,
  input  logic        ddr_dout_ready
);

  logic [1:0]  bank = 2'd0;
  logic [7:0]  page = 8'd0, off = 8'd0;
  wire  [17:0] addr = {bank, page, off};

  logic        wr_pend = 1'b0, rd_pend = 1'b0, rd_wait = 1'b0;
  logic [17:0] wr_addr = 18'd0, rd_addr = 18'd0;
  logic [7:0]  wr_data = 8'd0;
  logic [7:0]  q = 8'hFF;
  assign dout = q;

  // fill with E5 after en rises: 32768 64-bit words
  logic        en_q = 1'b0, filling = 1'b0;
  logic [14:0] fill_a = 15'd0;

  initial begin ddr_rd = 1'b0; ddr_we = 1'b0; ddr_addr = 29'd0; ddr_din = 64'd0; ddr_be = 8'd0; end

  always_ff @(posedge clk) begin
    // the CPU side
    if (en && wr) begin
      case (port)
        8'h95: begin bank <= din[7:6]; rd_pend <= 1'b1; end
        8'h96: begin page <= din; off <= 8'd0; rd_pend <= 1'b1; end
        8'h97: begin
          wr_pend <= 1'b1; wr_addr <= addr; wr_data <= din;
          off <= off + 8'd1; rd_pend <= 1'b1;
        end
        default: ;
      endcase
    end
    if (en && rd_end) begin off <= off + 8'd1; rd_pend <= 1'b1; end

    // the DDR3 side: one access at a time, a posted write before a read
    if (ddr_rd && !ddr_busy) ddr_rd <= 1'b0;
    if (ddr_we && !ddr_busy) ddr_we <= 1'b0;
    en_q <= en;
    if (en && !en_q) begin filling <= 1'b1; fill_a <= 15'd0; end
    if (rd_wait && ddr_dout_ready) begin
      q <= ddr_dout[{rd_addr[2:0], 3'b000} +: 8];
      rd_wait <= 1'b0;
    end
    if (!ddr_rd && !ddr_we && !rd_wait && filling) begin
      ddr_addr <= {4'b0011, 10'd0, fill_a};
      ddr_din  <= {8{8'hE5}};
      ddr_be   <= 8'hFF;
      ddr_we   <= 1'b1;
      fill_a   <= fill_a + 15'd1;
      if (&fill_a) filling <= 1'b0;
    end else if (!ddr_rd && !ddr_we && !rd_wait && !(en && wr && port == 8'h97)) begin
      if (wr_pend) begin
        ddr_addr <= {4'b0011, 10'd0, wr_addr[17:3]};
        ddr_din  <= {8{wr_data}};
        ddr_be   <= 8'd1 << wr_addr[2:0];
        ddr_we   <= 1'b1;
        wr_pend  <= 1'b0;
      end else if (rd_pend && !(en && (wr || rd_end))) begin
        ddr_addr <= {4'b0011, 10'd0, addr[17:3]};
        ddr_be   <= 8'hFF;
        ddr_rd   <= 1'b1;
        rd_addr  <= addr;
        rd_pend  <= 1'b0;
        rd_wait  <= 1'b1;
      end
    end
  end

endmodule
