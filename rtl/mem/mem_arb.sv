// One memory port for both caches. The data side has priority. A read owns
// the port until its last beat is back; writes are single beats.

module mem_arb
  import ooo_pkg::*;
(
  input  logic              clk,
  input  logic              rst_n,

  input  logic              i_req_valid_i,
  output logic              i_req_ready_o,
  input  logic [31:OFF_W]   i_req_line_i,
  output logic              i_resp_valid_o,

  input  logic              d_req_valid_i,
  output logic              d_req_ready_o,
  input  logic              d_req_we_i,
  input  logic [31:3]       d_req_addr_i,
  input  logic [BUS_W-1:0]  d_req_wdata_i,
  output logic              d_resp_valid_o,

  output logic              mem_req_valid_o,
  input  logic              mem_req_ready_i,
  output logic              mem_req_we_o,
  output logic [31:3]       mem_req_addr_o,
  output logic [BUS_W-1:0]  mem_req_wdata_o,
  input  logic              mem_resp_valid_i
);

  logic              busy_q, own_d_q;
  logic [BEAT_W-1:0] beat_q;
  logic              read_go;

  assign mem_req_valid_o = !busy_q && (d_req_valid_i || i_req_valid_i);
  assign mem_req_we_o    = d_req_valid_i && d_req_we_i;
  assign mem_req_addr_o  = d_req_valid_i ? d_req_addr_i : {i_req_line_i, {BEAT_W{1'b0}}};
  assign mem_req_wdata_o = d_req_wdata_i;
  assign d_req_ready_o   = !busy_q && mem_req_ready_i;
  assign i_req_ready_o   = !busy_q && mem_req_ready_i && !d_req_valid_i;
  assign read_go         = mem_req_valid_o && mem_req_ready_i && !mem_req_we_o;

  assign d_resp_valid_o  = mem_resp_valid_i && busy_q && own_d_q;
  assign i_resp_valid_o  = mem_resp_valid_i && busy_q && !own_d_q;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      busy_q  <= 1'b0;
      own_d_q <= 1'b0;
      beat_q  <= '0;
    end else if (read_go) begin
      busy_q  <= 1'b1;
      own_d_q <= d_req_valid_i;
      beat_q  <= '0;
    end else if (busy_q && mem_resp_valid_i) begin
      beat_q <= beat_q + BEAT_W'(1);
      if (beat_q == BEAT_W'(BEATS - 1)) busy_q <= 1'b0;
    end
  end

endmodule : mem_arb
