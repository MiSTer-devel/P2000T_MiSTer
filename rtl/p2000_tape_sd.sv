//-----------------------------------------------------------------------------
// The tape image on the SD card (OSD slot S0, hps_io sd_* / img_*).
//
// Mount: the whole .cas (up to 64 KB) is read sector by sector into the
// MDCR's image buffer through its download port (dl / dl_wr), so the deck
// sees the same download as before. A mount of nothing (img_size 0) ejects.
//
// Write-back: the MDCR pulses rec_done when a record has been written into a
// block; the block is marked dirty and, once the motor has stopped, the
// sectors that hold it (1280 bytes = 3 or 4 sectors of 512) are written back
// from the image buffer (MDCR port h_addr / h_q). Main does not let a mounted
// image grow, so a tape to record on is a .cas of blank (all-zero) blocks:
// the file size is the cassette's capacity.
//-----------------------------------------------------------------------------

module p2000_tape_sd #(
  parameter int AW = 16
) (
  input  logic          clk,

  input  logic          img_mounted,
  input  logic          img_readonly,
  input  logic [63:0]   img_size,
  output logic [31:0]   sd_lba,
  output logic          sd_rd,
  output logic          sd_wr,
  input  logic          sd_ack,
  input  logic  [8:0]   sd_buff_addr,
  input  logic  [7:0]   sd_buff_dout,
  output logic  [7:0]   sd_buff_din,
  input  logic          sd_buff_wr,

  // MDCR
  output logic          dl = 1'b0,      // loading the image
  output logic          dl_wr,
  output logic [24:0]   dl_addr,
  output logic  [7:0]   dl_data,
  output logic [AW-1:0] h_addr,
  input  logic  [7:0]   h_q,
  input  logic          rec_done,
  input  logic  [6:0]   rec_blk,
  input  logic          moving,

  output logic          readonly = 1'b0,
  output logic          unmount         // a mount of nothing: eject
);

  localparam int MAXSEC = (1 << AW) / 512;

  typedef enum logic [2:0] {IDLE, RD_REQ, RD_ACK, WR_PICK, WR_REQ, WR_ACK} st_t;
  st_t st = IDLE;

  logic [24:0] size = 25'd0;
  logic [7:0]  nsec = 8'd0;
  logic [7:0]  lba = 8'd0;
  logic [7:0]  lba_last = 8'd0;
  logic [63:0] dirty = 64'd0;
  logic [5:0]  wblk = 6'd0;
  logic        ack_q = 1'b0;

  assign sd_lba      = {24'd0, lba};
  assign sd_buff_din = h_q;
  assign h_addr      = AW'({lba, 9'd0}) + AW'(sd_buff_addr);
  assign dl_addr     = {8'd0, lba, sd_buff_addr};
  assign dl_data     = sd_buff_dout;
  assign dl_wr       = st == RD_ACK && sd_ack && sd_buff_wr && dl_addr < size;
  assign unmount     = img_mounted && img_size == 64'd0;

  // lowest dirty block
  logic [5:0] first_dirty;
  always_comb begin
    first_dirty = 6'd0;
    for (int i = 63; i >= 0; i--) if (dirty[i]) first_dirty = 6'(i);
  end
  wire [16:0] wb_start = {wblk, 10'd0} + {2'd0, wblk, 8'd0};   // wblk * 1280

  always_ff @(posedge clk) begin
    ack_q <= sd_ack;
    if (rec_done) dirty[rec_blk[5:0]] <= 1'b1;

    if (img_mounted) begin
      readonly <= img_readonly;
      dirty <= 64'd0;
      sd_rd <= 1'b0; sd_wr <= 1'b0;
      if (img_size != 64'd0) begin
        size <= img_size > 64'(1 << AW) ? 25'(1 << AW) + 25'd1 : img_size[24:0];
        nsec <= img_size >= 64'(1 << AW) ? 8'(MAXSEC) : 8'((img_size + 64'd511) >> 9);
        lba <= 8'd0; dl <= 1'b1; st <= RD_REQ;
      end else begin
        dl <= 1'b0; st <= IDLE;
      end
    end else case (st)
      IDLE:
        if (dirty != 64'd0 && !moving) begin wblk <= first_dirty; st <= WR_PICK; end

      RD_REQ: begin sd_rd <= 1'b1; if (sd_ack) begin sd_rd <= 1'b0; st <= RD_ACK; end end
      RD_ACK:
        if (ack_q && !sd_ack) begin
          if (lba == nsec - 8'd1) begin dl <= 1'b0; st <= IDLE; end
          else begin lba <= lba + 8'd1; st <= RD_REQ; end
        end

      WR_PICK: begin
        dirty[wblk] <= 1'b0;
        lba <= 8'(wb_start >> 9);
        lba_last <= 8'((wb_start + 17'd1279) >> 9);
        st <= WR_REQ;
      end
      WR_REQ: begin sd_wr <= 1'b1; if (sd_ack) begin sd_wr <= 1'b0; st <= WR_ACK; end end
      WR_ACK:
        if (ack_q && !sd_ack) begin
          if (lba == lba_last) st <= IDLE;
          else begin lba <= lba + 8'd1; st <= WR_REQ; end
        end

      default: st <= IDLE;
    endcase
  end

endmodule
