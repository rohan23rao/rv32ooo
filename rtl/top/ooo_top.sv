// Core, both caches and the memory port.

module ooo_top
  import ooo_pkg::*;
(
  input  logic              clk,
  input  logic              rst_n,

  // Memory. A write is one beat. A read asks for a line and gets its four
  // beats back in order, any number of cycles later.
  output logic              mem_req_valid_o,
  input  logic              mem_req_ready_i,
  output logic              mem_req_we_o,
  output logic [31:3]       mem_req_addr_o,
  output logic [BUS_W-1:0]  mem_req_wdata_o,
  input  logic              mem_resp_valid_i,
  input  logic [BUS_W-1:0]  mem_resp_data_i
);

  logic              ic_req_valid, ic_req_ready, ic_kill, ic_resp_hit, ic_miss;
  logic [31:3]       ic_req_addr;
  logic [63:0]       ic_resp_data;
  logic              dc_req_valid, dc_ld_ready, dc_st_ready, dc_req_we, dc_s1_kill, dc_resp_hit;
  logic              dc_store_done, dc_miss;
  logic [31:2]       dc_req_addr;
  logic [31:0]       dc_req_wdata, dc_resp_data;
  logic [3:0]        dc_req_be;

  logic              i_mreq_valid, i_mreq_ready, i_mresp_valid;
  logic [31:OFF_W]   i_mreq_line;
  logic              d_mreq_valid, d_mreq_ready, d_mreq_we, d_mresp_valid;
  logic [31:3]       d_mreq_addr;
  logic [BUS_W-1:0]  d_mreq_wdata;

  ooo_core u_core (
    .clk, .rst_n,
    .ic_req_valid_o  (ic_req_valid),
    .ic_req_ready_i  (ic_req_ready),
    .ic_req_addr_o   (ic_req_addr),
    .ic_kill_o       (ic_kill),
    .ic_resp_hit_i   (ic_resp_hit),
    .ic_resp_data_i  (ic_resp_data),
    .ic_miss_i       (ic_miss),
    .dc_req_valid_o  (dc_req_valid),
    .dc_ld_ready_i   (dc_ld_ready),
    .dc_st_ready_i   (dc_st_ready),
    .dc_req_we_o     (dc_req_we),
    .dc_req_addr_o   (dc_req_addr),
    .dc_req_wdata_o  (dc_req_wdata),
    .dc_req_be_o     (dc_req_be),
    .dc_s1_kill_o    (dc_s1_kill),
    .dc_resp_hit_i   (dc_resp_hit),
    .dc_resp_data_i  (dc_resp_data),
    .dc_store_done_i (dc_store_done),
    .dc_miss_i       (dc_miss)
  );

  icache u_icache (
    .clk, .rst_n,
    .req_valid_i      (ic_req_valid),
    .req_ready_o      (ic_req_ready),
    .req_addr_i       (ic_req_addr),
    .kill_i           (ic_kill),
    .resp_hit_o       (ic_resp_hit),
    .resp_data_o      (ic_resp_data),
    .miss_o           (ic_miss),
    .mem_req_valid_o  (i_mreq_valid),
    .mem_req_ready_i  (i_mreq_ready),
    .mem_req_line_o   (i_mreq_line),
    .mem_resp_valid_i (i_mresp_valid),
    .mem_resp_data_i
  );

  dcache u_dcache (
    .clk, .rst_n,
    .req_valid_i      (dc_req_valid),
    .ld_ready_o       (dc_ld_ready),
    .st_ready_o       (dc_st_ready),
    .req_we_i         (dc_req_we),
    .req_addr_i       (dc_req_addr),
    .req_wdata_i      (dc_req_wdata),
    .req_be_i         (dc_req_be),
    .s1_kill_i        (dc_s1_kill),
    .resp_hit_o       (dc_resp_hit),
    .resp_data_o      (dc_resp_data),
    .store_done_o     (dc_store_done),
    .miss_o           (dc_miss),
    .mem_req_valid_o  (d_mreq_valid),
    .mem_req_ready_i  (d_mreq_ready),
    .mem_req_we_o     (d_mreq_we),
    .mem_req_addr_o   (d_mreq_addr),
    .mem_req_wdata_o  (d_mreq_wdata),
    .mem_resp_valid_i (d_mresp_valid),
    .mem_resp_data_i
  );

  mem_arb u_arb (
    .clk, .rst_n,
    .i_req_valid_i  (i_mreq_valid),
    .i_req_ready_o  (i_mreq_ready),
    .i_req_line_i   (i_mreq_line),
    .i_resp_valid_o (i_mresp_valid),
    .d_req_valid_i  (d_mreq_valid),
    .d_req_ready_o  (d_mreq_ready),
    .d_req_we_i     (d_mreq_we),
    .d_req_addr_i   (d_mreq_addr),
    .d_req_wdata_i  (d_mreq_wdata),
    .d_resp_valid_o (d_mresp_valid),
    .mem_req_valid_o, .mem_req_ready_i, .mem_req_we_o, .mem_req_addr_o,
    .mem_req_wdata_o, .mem_resp_valid_i
  );

endmodule : ooo_top
