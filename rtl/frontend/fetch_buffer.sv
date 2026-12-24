// Fetch buffer: up to two instructions in, up to two out, first in first out.
// Decouples fetch from decode, so a full back end does not stop a refill and
// a one-instruction fetch group does not cost a decode slot.

module fetch_buffer
  import ooo_pkg::*;
#(
  localparam int unsigned PTR_W = $clog2(FB_ENTRIES),
  localparam int unsigned CNT_W = $clog2(FB_ENTRIES + 1)
) (
  input  logic             clk,
  input  logic             rst_n,
  input  logic             flush_i,
  input  logic [1:0]       wr_valid_i,   // either slot alone, or both
  input  fb_entry_t [1:0]  wr_data_i,
  output logic [1:0]       rd_valid_o,   // [1] implies [0]
  output fb_entry_t [1:0]  rd_data_o,
  input  logic [1:0]       rd_pop_i,     // 0, 1 or 2 entries
  output logic [CNT_W-1:0] count_o
);

  fb_entry_t        mem_q [FB_ENTRIES];
  logic [PTR_W-1:0] rd_q, wr_q, wr_p1, rd_p1;
  logic [CNT_W-1:0] cnt_q;
  logic [1:0]       n_wr;

  assign n_wr  = {1'b0, wr_valid_i[0]} + {1'b0, wr_valid_i[1]};
  assign wr_p1 = wr_q + PTR_W'(1);
  assign rd_p1 = rd_q + PTR_W'(1);

  assign count_o      = cnt_q;
  assign rd_valid_o   = {cnt_q >= CNT_W'(2), cnt_q >= CNT_W'(1)};
  assign rd_data_o[0] = mem_q[rd_q];
  assign rd_data_o[1] = mem_q[rd_p1];

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      rd_q  <= '0;
      wr_q  <= '0;
      cnt_q <= '0;
    end else if (flush_i) begin
      rd_q  <= '0;
      wr_q  <= '0;
      cnt_q <= '0;
    end else begin
      rd_q  <= rd_q + PTR_W'(rd_pop_i);
      wr_q  <= wr_q + PTR_W'(n_wr);
      cnt_q <= cnt_q + CNT_W'(n_wr) - CNT_W'(rd_pop_i);
    end
  end

  always_ff @(posedge clk) begin // no-reset: read only when counted
    for (int unsigned i = 0; i < FB_ENTRIES; i++) begin
      if ((|wr_valid_i) && (wr_q == PTR_W'(i)))
        mem_q[i] <= wr_valid_i[0] ? wr_data_i[0] : wr_data_i[1];
      else if ((&wr_valid_i) && (wr_p1 == PTR_W'(i)))
        mem_q[i] <= wr_data_i[1];
    end
  end

`ifndef SYNTHESIS
  a_fb_no_overflow : assert property (@(posedge clk) disable iff (!rst_n)
    int'(cnt_q) + int'(n_wr) - int'(rd_pop_i) <= int'(FB_ENTRIES))
    else $error("fetch_buffer: overflow");
  a_fb_no_underflow : assert property (@(posedge clk) disable iff (!rst_n)
    int'(rd_pop_i) <= int'(cnt_q))
    else $error("fetch_buffer: popped more than it holds");
`endif

endmodule : fetch_buffer
