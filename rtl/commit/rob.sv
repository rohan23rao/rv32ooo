// Reorder buffer: a circular queue in program order.
//
// Written at dispatch, marked done from the result buses, read at the head.
// Up to two instructions retire per cycle. Nothing here holds a result: the
// value is in the physical register file, and retiring means the committed
// map takes the new mapping and the old physical register is freed.
//
// Exceptions wait for the head. One register holds the cause of the oldest
// exception seen so far, since only the oldest can ever be taken. When the
// instruction that owns it reaches the head everything is flushed and fetch
// goes to mtvec. A mispredict in the same cycle belongs to a younger branch
// and loses.

module rob
  import ooo_pkg::*;
#(
  localparam int unsigned CNT_W = $clog2(ROB_ENTRIES + 1)
) (
  input  logic              clk,
  input  logic              rst_n,

  // dispatch
  output logic [CNT_W-1:0]  free_o,
  output logic              empty_o,
  output rob_idx_t          tail_o,
  input  logic [1:0]        disp_valid_i,
  input  uop_t [1:0]        disp_dec_i,
  input  iq_uop_t [1:0]     disp_uop_i,
  input  preg_t [1:0]       disp_pd_old_i,

  // completion: the three result buses and the store address. A branch is
  // done when br_i says so.
  input  wb_t [2:0]         wb_i,
  input  logic              wb1_br_i,
  input  logic              st_done_i,
  input  rob_idx_t          st_rob_i,

  // exceptions found while executing, already checked against a kill
  input  exc_t              exc_br_i,
  input  exc_t              exc_mem_i,

  input  br_res_t           br_i,

  // retirement
  output commit_t [1:0]     commit_o,
  output logic              flush_o,        // exception or mret at the head
  output logic              trap_o,         // it is an exception
  output exc_cause_t        trap_cause_o,
  output logic [31:0]       trap_tval_o,
  output pc_t               trap_pc_o,
  output logic              mret_o,
  output rob_idx_t          head_o
);

  localparam int unsigned N = ROB_ENTRIES;

  typedef struct packed {
    pc_t    pc;
    areg_t  rd;
    logic   wr;
    preg_t  pd;
    preg_t  pd_old;
    logic   is_ld;
    logic   is_st;
    logic   is_mret;
  } ent_t;

  ent_t             ent_q  [N];
  logic [N-1:0]     done_q, exc_q;
  rob_idx_t         head_q, tail_q;
  logic [CNT_W-1:0] cnt_q;

  rob_idx_t idx1, head1;
  assign idx1   = disp_uop_i[1].rob;
  assign head1  = head_q + rob_idx_t'(1);
  assign head_o = head_q;
  assign tail_o = tail_q;

  assign free_o  = CNT_W'(N) - cnt_q;
  assign empty_o = (cnt_q == '0);

  // ---- retire ----
  logic [1:0] ret;
  ent_t       h0, h1;
  assign h0 = ent_q[head_q];
  assign h1 = ent_q[head1];

  // An exception or mret at the head is seen in one cycle and flushes in the
  // next, so that the flush leaves from a register. Nothing retires meanwhile:
  // the head stays where it is, and nothing older can kill it.
  logic take_q;
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) take_q <= 1'b0;
    else        take_q <= (cnt_q != '0) && !take_q
                       && (exc_q[head_q] || (done_q[head_q] && h0.is_mret));
  end

  assign ret[0] = (cnt_q != '0) && done_q[head_q] && !exc_q[head_q] && (!h0.is_mret || take_q);
  assign ret[1] = ret[0] && !h0.is_mret
               && (cnt_q > CNT_W'(1)) && done_q[head1] && !exc_q[head1];

  assign trap_o      = take_q && !h0.is_mret;
  assign mret_o      = take_q && h0.is_mret;
  assign flush_o     = take_q;
  assign trap_pc_o   = h0.pc;

  always_comb begin
    commit_o[0] = '{valid: ret[0], wr: h0.wr, rd: h0.rd, pd: h0.pd, pd_old: h0.pd_old,
                    is_ld: h0.is_ld, is_st: h0.is_st};
    commit_o[1] = '{valid: ret[1], wr: h1.wr, rd: h1.rd, pd: h1.pd, pd_old: h1.pd_old,
                    is_ld: h1.is_ld, is_st: h1.is_st};
  end

  // ---- pointers ----
  rob_idx_t br_tail;
  assign br_tail = br_i.rob + rob_idx_t'(1);

  logic [1:0]       n_disp, n_ret;
  rob_idx_t         head_d;
  assign n_disp = {1'b0, disp_valid_i[0]} + {1'b0, disp_valid_i[1]};
  assign n_ret  = {1'b0, ret[0]} + {1'b0, ret[1]};
  assign head_d = head_q + rob_idx_t'(n_ret);

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      head_q <= '0;
      tail_q <= '0;
      cnt_q  <= '0;
    end else if (flush_o) begin
      head_q <= '0;
      tail_q <= '0;
      cnt_q  <= '0;
    end else begin
      head_q <= head_d;
      if (br_i.valid && br_i.mispredict) begin
        // the branch itself is still in here, so the count is at least one
        tail_q <= br_tail;
        cnt_q  <= {1'b0, rob_idx_t'(br_i.rob - head_d)} + CNT_W'(1);
      end else begin
        tail_q <= tail_q + rob_idx_t'(n_disp);
        cnt_q  <= cnt_q + CNT_W'(n_disp) - CNT_W'(n_ret);
      end
    end
  end

  // ---- entries ----
  always_ff @(posedge clk) begin // no-reset: read only inside head..tail
    for (int unsigned i = 0; i < N; i++) begin
      for (int s = 0; s < 2; s++) begin
        if (disp_valid_i[s] && (disp_uop_i[s].rob == rob_idx_t'(i))) begin
          ent_q[i] <= '{pc: disp_dec_i[s].pc, rd: disp_dec_i[s].rd, wr: disp_uop_i[s].wr,
                        pd: disp_uop_i[s].pd, pd_old: disp_pd_old_i[s],
                        is_ld: disp_dec_i[s].fu == FU_LD, is_st: disp_dec_i[s].fu == FU_ST,
                        is_mret: disp_dec_i[s].is_mret};
        end
      end
    end
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      done_q <= '0;
      exc_q  <= '0;
    end else begin
      for (int w = 0; w < 3; w++)
        if (wb_i[w].valid && !((w == 1) && wb1_br_i)) done_q[wb_i[w].rob] <= 1'b1;
      if (st_done_i)  done_q[st_rob_i] <= 1'b1;
      if (br_i.valid) done_q[br_i.rob] <= 1'b1;
      if (exc_br_i.valid)  exc_q[exc_br_i.rob]  <= 1'b1;
      if (exc_mem_i.valid) exc_q[exc_mem_i.rob] <= 1'b1;
      // last: a dispatch into an entry wins over a killed writer's leftovers
      for (int s = 0; s < 2; s++) begin
        if (disp_valid_i[s]) begin
          done_q[disp_uop_i[s].rob] <= (disp_dec_i[s].fu == FU_NONE);
          exc_q[disp_uop_i[s].rob]  <= disp_dec_i[s].exc;
        end
      end
    end
  end

  // ---- oldest exception ----
  exc_t exc_x_q, exc_x_d, exc_live;

  function automatic logic older(rob_idx_t a, rob_idx_t b, rob_idx_t head);
    return rob_idx_t'(a - head) < rob_idx_t'(b - head);
  endfunction

  // drop it if a mispredicted branch older than it is resolving
  always_comb begin
    exc_live = exc_x_q;
    if (br_i.valid && br_i.mispredict && older(br_i.rob, exc_x_q.rob, head_q))
      exc_live.valid = 1'b0;
  end

  always_comb begin
    exc_x_d = exc_live;
    // execution can find one older than what is held
    if (exc_br_i.valid && (!exc_x_d.valid || older(exc_br_i.rob, exc_x_d.rob, head_q)))
      exc_x_d = exc_br_i;
    if (exc_mem_i.valid && (!exc_x_d.valid || older(exc_mem_i.rob, exc_x_d.rob, head_q)))
      exc_x_d = exc_mem_i;
    // dispatch is always younger
    for (int s = 0; s < 2; s++)
      if (disp_valid_i[s] && disp_dec_i[s].exc && !exc_x_d.valid)
        exc_x_d = '{valid: 1'b1, rob: disp_uop_i[s].rob, cause: disp_dec_i[s].cause,
                    tval: disp_dec_i[s].tval};
    if (flush_o) exc_x_d.valid = 1'b0;
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) exc_x_q <= '0;
    else        exc_x_q <= exc_x_d;
  end

  assign trap_cause_o = exc_x_q.cause;
  assign trap_tval_o  = exc_x_q.tval;

`ifndef SYNTHESIS
  a_rob_slots : assert property (@(posedge clk) disable iff (!rst_n)
    int'(cnt_q) + int'(n_disp) <= int'(N))
    else $error("rob: overflow");
  a_rob_idx1 : assert property (@(posedge clk) disable iff (!rst_n)
    disp_valid_i[1] |-> (idx1 == tail_q + rob_idx_t'(disp_valid_i[0])))
    else $error("rob: slot 1 written out of order");
  a_rob_cnt : assert property (@(posedge clk) disable iff (!rst_n)
    rob_idx_t'(cnt_q) == rob_idx_t'(tail_q - head_q))
    else $error("rob: count does not match the pointers");
  a_trap_is_oldest : assert property (@(posedge clk) disable iff (!rst_n)
    trap_o |-> exc_x_q.valid && (exc_x_q.rob == head_q))
    else $error("rob: taking an exception that is not the held one");
  a_no_commit_past_exception : assert property (@(posedge clk) disable iff (!rst_n)
    !(ret[1] && exc_q[head_q]) && !(ret[0] && exc_q[head_q]) && !(ret[1] && exc_q[head1]))
    else $error("rob: committed at or past an exception");
  a_mispredict_not_at_flush : assert property (@(posedge clk) disable iff (!rst_n)
    flush_o && trap_o && br_i.valid |-> (br_i.rob != head_q))
    else $error("rob: the trapping instruction resolved as a branch");
`endif

endmodule : rob
