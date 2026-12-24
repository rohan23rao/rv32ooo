// Free list: a circular queue of physical register numbers.
//
// The queue has NPHYS-32 places, exactly the registers that are not in the
// committed map. Every register-writing instruction takes one from the head
// at rename, and at commit puts one back at the tail: the old mapping of its
// destination. Committing an instruction therefore moves the tail and the
// committed head together, so the tail always equals the committed head and
// only one of them is stored.
//
//            commit_q              head_q
//               |  taken, in flight   |   free
//     ... ------+---------------------+----------- ... (wraps to commit_q)
//
// Entries between commit_q and head_q are not overwritten while their
// instructions are in flight. Undoing a mispredict is moving head_q back to
// where the branch left it; nothing has to be pushed.

module free_list
  import ooo_pkg::*;
#(
  localparam int unsigned DEPTH = NPHYS - 32,
  localparam int unsigned IDX_W = (DEPTH > 1) ? $clog2(DEPTH) : 1,
  localparam int unsigned PTR_W = $clog2(DEPTH) + 1    // one wrap bit
) (
  input  logic               clk,
  input  logic               rst_n,

  // allocate: slot 0 takes the head, slot 1 the next one if slot 0 took one
  input  logic [1:0]         alloc_i,
  input  logic               first_i,        // slot 0 wants one, taken or not
  output preg_t [1:0]        preg_o,
  output logic [PTR_W-1:0]   free_cnt_o,

  // free the old mapping of committing instructions
  input  logic [1:0]         free_i,
  input  preg_t [1:0]        free_preg_i,

  // checkpoints hold the head as it was after the branch
  input  logic               ckpt_we_i,
  input  ckpt_t              ckpt_id_i,
  input  logic               ckpt_slot_i,      // which slot is the branch
  input  logic               restore_i,
  input  ckpt_t              restore_id_i,
  input  logic               flush_i           // back to the committed state
);

  preg_t            mem_q  [DEPTH];
  logic [PTR_W-1:0] head_q, commit_q;
  logic [PTR_W-1:0] ckpt_q [CKPTS];

  logic [PTR_W-1:0] head_s1, head_s2, commit_s1, commit_d;

  assign head_s1   = head_q + PTR_W'(alloc_i[0]);
  assign head_s2   = head_s1 + PTR_W'(alloc_i[1]);
  assign commit_s1 = commit_q + PTR_W'(free_i[0]);
  assign commit_d  = commit_s1 + PTR_W'(free_i[1]);

  assign preg_o[0]  = mem_q[head_q[IDX_W-1:0]];
  // Slot 1 never goes without slot 0, so what it gets can be read out before
  // it is known whether they go. alloc_i comes late.
  logic [PTR_W-1:0] head_1st;
  assign head_1st   = head_q + PTR_W'(first_i);
  assign preg_o[1]  = mem_q[head_1st[IDX_W-1:0]];
  assign free_cnt_o = PTR_W'(DEPTH) - (head_q - commit_q);

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      head_q   <= '0;
      commit_q <= '0;
    end else begin
      commit_q <= commit_d;
      if (flush_i)        head_q <= commit_d;
      else if (restore_i) head_q <= ckpt_q[restore_id_i];
      else                head_q <= head_s2;
    end
  end

  always_ff @(posedge clk) begin // no-reset: written before the branch can resolve
    if (ckpt_we_i) ckpt_q[ckpt_id_i] <= ckpt_slot_i ? head_s2 : head_s1;
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      for (int i = 0; i < DEPTH; i++) mem_q[i] <= preg_t'(32 + i);
    end else begin
      for (int unsigned i = 0; i < DEPTH; i++) begin
        if (free_i[0] && (commit_q[IDX_W-1:0] == IDX_W'(i)))
          mem_q[i] <= free_preg_i[0];
        else if (free_i[1] && (commit_s1[IDX_W-1:0] == IDX_W'(i)))
          mem_q[i] <= free_preg_i[1];
      end
    end
  end

`ifndef SYNTHESIS
  a_fl_no_underflow : assert property (@(posedge clk) disable iff (!rst_n)
    int'(alloc_i[0]) + int'(alloc_i[1]) <= int'(free_cnt_o))
    else $error("free_list: allocated more than it holds");
  a_fl_bound : assert property (@(posedge clk) disable iff (!rst_n)
    (head_q - commit_q) <= PTR_W'(DEPTH))
    else $error("free_list: head passed the committed head");
`endif

endmodule : free_list
