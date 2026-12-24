// Unbounded proof on the free list alone: with any legal use, allocation and
// commit never pass each other, and no register is ever in the queue
// twice. Mispredicts are left to rename_fv.

module free_list_fv
  import ooo_pkg::*;
#(
  localparam int unsigned D = NPHYS - 32,
  localparam int unsigned P = $clog2(D) + 1
) (
  input logic         clk,
  input logic [1:0]   alloc, free,
  input logic         flush
);
  logic rst_n = 1'b0;
  always_ff @(posedge clk) rst_n <= 1'b1;

  preg_t [1:0]    pd;
  logic [P-1:0]   cnt;
  logic [P-1:0]   out;                          // in flight

  assign out = P'(D) - cnt;

  logic [1:0]     n_free;
  assign n_free = {1'b0, free[0]} + {1'b0, free[1]};

  // The register an instruction frees comes from the committed map. Here it is
  // the one its own place in the queue held before, which is the simplest
  // environment that keeps every register in one place.
  preg_t [1:0] back;
  logic [P-1:0] cq;
  assign cq      = dut.commit_q;
  assign back[0] = dut.mem_q[cq[P-2:0]];
  assign back[1] = free[0] ? dut.mem_q[P'(cq + 1'b1) & P'(D - 1)] : dut.mem_q[cq[P-2:0]];

  always_comb begin
    assume (int'(alloc[0]) + int'(alloc[1]) <= int'(cnt));
    assume (P'(n_free) <= out);
    assume (!flush || (alloc == 2'b00));
  end

  free_list dut (
    .clk, .rst_n,
    .alloc_i (alloc), .first_i (alloc[0]), .preg_o (pd), .free_cnt_o (cnt),
    .free_i (free), .free_preg_i (back),
    .ckpt_we_i (1'b0), .ckpt_id_i ('0), .ckpt_slot_i (1'b0),
    .restore_i (1'b0), .restore_id_i ('0), .flush_i (flush)
  );

  // any two places, the same two in every cycle
  logic [P-2:0] i, j;
  always_ff @(posedge clk) begin
    i <= i;
    j <= j;
  end

  always_comb begin
    if (rst_n) begin
      p_bound:    assert (cnt <= P'(D));
      p_distinct: assert ((i == j) || (dut.mem_q[i] != dut.mem_q[j]));
      p_not_arch: assert (dut.mem_q[i] >= 32);
    end
  end
endmodule : free_list_fv
