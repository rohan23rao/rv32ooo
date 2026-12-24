// Simulation top: the core with its caches, and the monitors around it. The
// memory and the reference model are in ooo_tb.cpp.

module ooo_tb
  import ooo_pkg::*;
(
  input  logic              clk,
  input  logic              rst_n,
  input  logic              dump_i,        // report coverage
  input  logic              stat_clear_i,  // the measured region starts
  input  logic              stat_dump_i,   // and ends

  output logic              mem_req_valid_o,
  input  logic              mem_req_ready_i,
  output logic              mem_req_we_o,
  output logic [31:3]       mem_req_addr_o,
  output logic [BUS_W-1:0]  mem_req_wdata_o,
  input  logic              mem_resp_valid_i,
  input  logic [BUS_W-1:0]  mem_resp_data_i
);

  ooo_top dut (.*);

  monitor  u_mon (.clk, .rst_n);
  coverage u_cov (.clk, .rst_n, .dump_i);
  stats    u_st  (.clk, .rst_n, .clear_i(stat_clear_i), .dump_i(stat_dump_i));

endmodule : ooo_tb
