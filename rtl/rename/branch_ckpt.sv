// Allocates branch checkpoints and keeps the mask of unresolved branches.
//
// Every instruction leaves rename with a mask: one bit per checkpoint whose
// branch is older and not resolved. A correct branch clears its bit
// everywhere. A mispredicted one kills whatever has the bit set. This module
// also holds the predictor state to go back to; the map, the free-list head
// and the queue tails are checkpointed where they live, under the same id.

module branch_ckpt
  import ooo_pkg::*;
(
  input  logic        clk,
  input  logic        rst_n,

  output logic        avail_o,
  output ckpt_t       id_o,           // checkpoint the next branch gets
  output br_mask_t    mask_o,         // mask for an instruction renamed now

  input  logic        alloc_i,
  input  ghr_t        ghr_i,
  input  ghr_t        pht_idx_i,
  input  ras_ptr_t    ras_ptr_i,
  input  pc_t         ras_top_i,

  input  br_res_t     br_i,
  output ghr_t        br_ghr_o,
  output ghr_t        br_pht_idx_o,
  output ras_ptr_t    br_ras_ptr_o,
  output pc_t         br_ras_top_o,

  input  logic        flush_i
);

  br_mask_t valid_q, valid_now;
  br_mask_t older_q [CKPTS];          // branches older than this one

  ghr_t     ghr_q [CKPTS];
  ghr_t     pht_q [CKPTS];
  ras_ptr_t rptr_q [CKPTS];
  pc_t      rtop_q [CKPTS];

  // Checkpoints still live after this cycle's resolution. A resolving branch
  // gives its own up; a mispredict also frees those of younger branches.
  always_comb begin
    valid_now = br_clear(br_i, valid_q);
    for (int c = 0; c < CKPTS; c++)
      if (br_kill(br_i, older_q[c])) valid_now[c] = 1'b0;
  end

  assign mask_o  = valid_now;
  // allocate from what was free at the start of the cycle
  assign avail_o = !(&valid_q);
  always_comb begin
    id_o = '0;
    for (int c = CKPTS - 1; c >= 0; c--)
      if (!valid_q[c]) id_o = ckpt_t'(c);
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      valid_q <= '0;
      for (int c = 0; c < CKPTS; c++) older_q[c] <= '0;
    end else begin
      valid_q <= flush_i ? '0 : valid_now;
      for (int c = 0; c < CKPTS; c++) older_q[c] <= br_clear(br_i, older_q[c]);
      if (alloc_i && !flush_i) begin
        valid_q[id_o] <= 1'b1;
        older_q[id_o] <= valid_now;
      end
    end
  end

  always_ff @(posedge clk) begin // no-reset: qualified by valid_q
    if (alloc_i) begin
      ghr_q[id_o]  <= ghr_i;
      pht_q[id_o]  <= pht_idx_i;
      rptr_q[id_o] <= ras_ptr_i;
      rtop_q[id_o] <= ras_top_i;
    end
  end

  assign br_ghr_o     = ghr_q[br_i.ckpt];
  assign br_pht_idx_o = pht_q[br_i.ckpt];
  assign br_ras_ptr_o = rptr_q[br_i.ckpt];
  assign br_ras_top_o = rtop_q[br_i.ckpt];

`ifndef SYNTHESIS
  a_ckpt_resolve_live : assert property (@(posedge clk) disable iff (!rst_n)
    br_i.valid |-> valid_q[br_i.ckpt])
    else $error("branch_ckpt: a branch resolved without a checkpoint");
`endif

endmodule : branch_ckpt
