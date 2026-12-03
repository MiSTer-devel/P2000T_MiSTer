//-----------------------------------------------------------------------------
// True dual-port RAM, one clock, registered outputs (read-during-write on a
// port: not relied on). Quartus 17 copies an inferred RAM once per
// read port when one port both writes and reads, so this instantiates
// altsyncram directly; Verilator gets the behavioural model.
//-----------------------------------------------------------------------------

module dpram #(
  parameter int AW = 11,
  parameter int DW = 8,
  parameter     INIT = "UNUSED"               // .mif for Quartus (not used in Verilator)
) (
  input  logic          clk,
  input  logic [AW-1:0] a_addr,
  input  logic          a_we,
  input  logic [DW-1:0] a_d,
  output logic [DW-1:0] a_q,
  input  logic [AW-1:0] b_addr,
  input  logic          b_we,
  input  logic [DW-1:0] b_d,
  output logic [DW-1:0] b_q
);

`ifdef VERILATOR
  logic [DW-1:0] mem [0:(1<<AW)-1];
  always_ff @(posedge clk) begin
    if (a_we) mem[a_addr] <= a_d;
    a_q <= mem[a_addr];
  end
  always_ff @(posedge clk) begin
    if (b_we) mem[b_addr] <= b_d;
    b_q <= mem[b_addr];
  end
`else
  altsyncram #(
    .operation_mode                     ("BIDIR_DUAL_PORT"),
    .width_a                            (DW),
    .widthad_a                          (AW),
    .numwords_a                         (1 << AW),
    .width_b                            (DW),
    .widthad_b                          (AW),
    .numwords_b                         (1 << AW),
    .width_byteena_a                    (1),
    .width_byteena_b                    (1),
    .outdata_reg_a                      ("UNREGISTERED"),
    .outdata_reg_b                      ("UNREGISTERED"),
    .address_reg_b                      ("CLOCK0"),
    .indata_reg_b                       ("CLOCK0"),
    .wrcontrol_wraddress_reg_b          ("CLOCK0"),
    .clock_enable_input_a               ("BYPASS"),
    .clock_enable_input_b               ("BYPASS"),
    .clock_enable_output_a              ("BYPASS"),
    .clock_enable_output_b              ("BYPASS"),
    .read_during_write_mode_port_a      ("DONT_CARE"),
    .read_during_write_mode_port_b      ("DONT_CARE"),
    .power_up_uninitialized             ("FALSE"),
    .init_file                          (INIT),
    .intended_device_family             ("Cyclone V"),
    .lpm_type                           ("altsyncram")
  ) ram (
    .clock0         (clk),
    .address_a      (a_addr),
    .wren_a         (a_we),
    .data_a         (a_d),
    .q_a            (a_q),
    .address_b      (b_addr),
    .wren_b         (b_we),
    .data_b         (b_d),
    .q_b            (b_q),
    .aclr0          (1'b0),
    .aclr1          (1'b0),
    .addressstall_a (1'b0),
    .addressstall_b (1'b0),
    .byteena_a      (1'b1),
    .byteena_b      (1'b1),
    .clock1         (1'b1),
    .clocken0       (1'b1),
    .clocken1       (1'b1),
    .clocken2       (1'b1),
    .clocken3       (1'b1),
    .eccstatus      (),
    .rden_a         (1'b1),
    .rden_b         (1'b1)
  );
`endif

endmodule
