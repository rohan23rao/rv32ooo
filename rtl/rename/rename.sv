// Rename and dispatch, one cycle.
//
// Takes up to two decoded instructions, gives each destination a new
// physical register, looks up the sources, and writes the pair into the
// reorder buffer, the issue queue and the load/store queue.
//
// The slots go in order: slot 1 only leaves with or after slot 0. When only
// slot 0 finds everything it needs, it goes alone. That is what keeps a
// configuration with one checkpoint or two queue entries from deadlocking on
// a pair that needs two.
//
// csr and mret run alone: they wait for the reorder buffer to drain and hold
// everything behind them until they commit. A csr therefore reads and writes
// with nothing speculative around it.

module rename
  import ooo_pkg::*;
#(
  localparam int unsigned ROB_CNT_W = $clog2(ROB_ENTRIES + 1),
  localparam int unsigned IQ_CNT_W  = $clog2(IQ_ENTRIES + 1),
  localparam int unsigned LQ_CNT_W  = $clog2(LQ_ENTRIES + 1),
  localparam int unsigned SQ_CNT_W  = $clog2(SQ_ENTRIES + 1),
  localparam int unsigned FL_CNT_W  = $clog2(NPHYS - 32) + 1
) (
  input  logic              clk,
  input  logic              rst_n,

  // decoded pair
  input  logic [1:0]        uop_valid_i,
  input  uop_t [1:0]        uop_i,
  output logic [1:0]        uop_fire_o,

  // room downstream
  input  logic [ROB_CNT_W-1:0] rob_free_i,
  input  logic                 rob_empty_i,
  input  logic [IQ_CNT_W-1:0]  iq_free_i,
  input  logic [LQ_CNT_W-1:0]  lq_free_i,
  input  logic [SQ_CNT_W-1:0]  sq_free_i,
  input  rob_idx_t             rob_tail_i,
  input  lq_idx_t              lq_tail_i,
  input  sq_idx_t              sq_tail_i,

  // dispatched pair
  output logic [1:0]        disp_valid_o,    // to the reorder buffer
  output logic [1:0]        disp_iq_o,       // also to the issue queue
  output logic [1:0]        disp_ld_o,
  output logic [1:0]        disp_st_o,
  output iq_uop_t [1:0]     disp_uop_o,
  output logic [1:0]        disp_rdy1_o,
  output logic [1:0]        disp_rdy2_o,
  output br_mask_t [1:0]    disp_mask_o,
  output preg_t [1:0]       disp_pd_old_o,

  // checkpoint written this cycle, for the queues' tails
  output logic              ckpt_we_o,
  output ckpt_t             ckpt_id_o,
  output logic              ckpt_slot_o,

  input  wake_t [2:0]       wake_i,
  input  commit_t [1:0]     commit_i,
  input  br_res_t           br_i,
  input  logic              flush_i,

  // predictor state of the resolving branch
  output ghr_t              br_ghr_o,
  output ghr_t              br_pht_idx_o,
  output ras_ptr_t          br_ras_ptr_o,
  output pc_t               br_ras_top_o
);

  logic [1:0]          needs_iq, is_ld, is_st, is_br, is_sys, wr, fire;
  logic [FL_CNT_W-1:0] fl_cnt;
  logic                ckpt_avail, killed, sys_q;
  ckpt_t               ckpt_id;
  br_mask_t            mask_now;
  preg_t [1:0]         pd_new, ps1, ps2, pd_old;

  // decoded instructions are younger than any branch in the back end
  assign killed = flush_i || (br_i.valid && br_i.mispredict);

  always_comb begin
    for (int s = 0; s < 2; s++) begin
      needs_iq[s] = (uop_i[s].fu != FU_NONE);
      is_ld[s]    = (uop_i[s].fu == FU_LD);
      is_st[s]    = (uop_i[s].fu == FU_ST);
      is_br[s]    = uop_i[s].is_br;
      is_sys[s]   = uop_i[s].is_sys;
      wr[s]       = uop_i[s].wr;
    end
  end

  // ---- which slots can go ----
  logic ok0, ok1, v0;
  assign v0 = uop_valid_i[0];

  assign ok0 = (rob_free_i != '0)
            && (!needs_iq[0] || (iq_free_i != '0))
            && (!is_ld[0]    || (lq_free_i != '0))
            && (!is_st[0]    || (sq_free_i != '0))
            && (!wr[0]       || (fl_cnt != '0))
            && (!is_br[0]    || ckpt_avail)
            && (!is_sys[0]   || rob_empty_i);

  // what slot 1 needs on top of slot 0
  assign ok1 = (rob_free_i > ROB_CNT_W'(v0))
            && (!needs_iq[1] || (iq_free_i > IQ_CNT_W'(v0 && needs_iq[0])))
            && (!is_ld[1]    || (lq_free_i > LQ_CNT_W'(v0 && is_ld[0])))
            && (!is_st[1]    || (sq_free_i > SQ_CNT_W'(v0 && is_st[0])))
            && (!wr[1]       || (fl_cnt    > FL_CNT_W'(v0 && wr[0])))
            && (!is_br[1]    || (ckpt_avail && !(v0 && is_br[0])))
            && (!is_sys[1]   || (rob_empty_i && !v0))
            && !(v0 && is_sys[0]);

  assign fire[0] = v0 && ok0 && !killed && !sys_q;
  assign fire[1] = uop_valid_i[1] && ok1 && (!v0 || fire[0]) && !killed && !sys_q;
  assign uop_fire_o = fire;

  // a csr or mret is in flight
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n)                      sys_q <= 1'b0;
    else if (|(fire & is_sys))       sys_q <= 1'b1;
    else if (sys_q && rob_empty_i)   sys_q <= 1'b0;
  end

  // ---- rename ----
  logic ckpt_we, ckpt_slot, first;
  assign first     = v0 && wr[0];
  assign ckpt_we   = |(fire & is_br);
  assign ckpt_slot = !(fire[0] && is_br[0]);

  free_list u_free_list (
    .clk, .rst_n,
    .alloc_i      (fire & wr),
    .first_i      (first),
    .preg_o       (pd_new),
    .free_cnt_o   (fl_cnt),
    .free_i       ({commit_i[1].valid && commit_i[1].wr, commit_i[0].valid && commit_i[0].wr}),
    .free_preg_i  ({commit_i[1].pd_old, commit_i[0].pd_old}),
    .ckpt_we_i    (ckpt_we),
    .ckpt_id_i    (ckpt_id),
    .ckpt_slot_i  (ckpt_slot),
    .restore_i    (br_i.valid && br_i.mispredict),
    .restore_id_i (br_i.ckpt),
    .flush_i
  );

  map_table u_map (
    .clk, .rst_n,
    .rs1_i        ({uop_i[1].rs1, uop_i[0].rs1}),
    .rs2_i        ({uop_i[1].rs2, uop_i[0].rs2}),
    .rd_i         ({uop_i[1].rd, uop_i[0].rd}),
    .ps1_o        (ps1),
    .ps2_o        (ps2),
    .pd_old_o     (pd_old),
    .we_i         (fire & wr),
    .first_i      (first),
    .pd_i         (pd_new),
    .commit_we_i  ({commit_i[1].valid && commit_i[1].wr, commit_i[0].valid && commit_i[0].wr}),
    .commit_rd_i  ({commit_i[1].rd, commit_i[0].rd}),
    .commit_pd_i  ({commit_i[1].pd, commit_i[0].pd}),
    .ckpt_we_i    (ckpt_we),
    .ckpt_id_i    (ckpt_id),
    .ckpt_slot_i  (ckpt_slot),
    .restore_i    (br_i.valid && br_i.mispredict),
    .restore_id_i (br_i.ckpt),
    .flush_i
  );

  busy_table u_busy (
    .clk, .rst_n,
    .set_i      (fire & wr),
    .first_i    (first),
    .set_preg_i (pd_new),
    .wake_i,
    .ps1_i      (ps1),
    .ps2_i      (ps2),
    .rdy1_o     (disp_rdy1_o),
    .rdy2_o     (disp_rdy2_o)
  );

  branch_ckpt u_ckpt (
    .clk, .rst_n,
    .avail_o   (ckpt_avail),
    .id_o      (ckpt_id),
    .mask_o    (mask_now),
    .alloc_i   (ckpt_we),
    .ghr_i     (uop_i[ckpt_slot].ghr),
    .pht_idx_i (uop_i[ckpt_slot].pht_idx),
    .ras_ptr_i (uop_i[ckpt_slot].ras_ptr),
    .ras_top_i (uop_i[ckpt_slot].ras_top),
    .br_i,
    .br_ghr_o, .br_pht_idx_o, .br_ras_ptr_o, .br_ras_top_o,
    .flush_i
  );

  // ---- dispatch ----
  always_comb begin
    for (int s = 0; s < 2; s++) begin
      disp_uop_o[s]            = '0;
      disp_uop_o[s].fu         = uop_i[s].fu;
      disp_uop_o[s].alu_op     = uop_i[s].alu_op;
      disp_uop_o[s].funct3     = uop_i[s].funct3;
      disp_uop_o[s].pc         = uop_i[s].pc;
      disp_uop_o[s].imm        = uop_i[s].imm;
      disp_uop_o[s].op1_pc     = uop_i[s].op1_pc;
      disp_uop_o[s].op2_imm    = uop_i[s].op2_imm;
      disp_uop_o[s].is_jalr    = uop_i[s].is_jalr;
      disp_uop_o[s].pred_taken = uop_i[s].pred_taken;
      disp_uop_o[s].pred_tgt   = uop_i[s].pred_tgt;
      disp_uop_o[s].ckpt       = ckpt_id;
      disp_uop_o[s].wr         = wr[s];
      disp_uop_o[s].pd         = wr[s] ? pd_new[s] : '0;
      disp_uop_o[s].ps1        = ps1[s];
      disp_uop_o[s].ps2        = ps2[s];
    end
    // slot 1 takes the place after slot 0's, if slot 0 is taking one
    disp_uop_o[0].rob = rob_tail_i;
    disp_uop_o[0].lq  = lq_tail_i;
    disp_uop_o[0].sq  = sq_tail_i;
    disp_uop_o[1].rob = rob_tail_i + rob_idx_t'(v0);
    disp_uop_o[1].lq  = lq_tail_i + lq_idx_t'(v0 && is_ld[0]);
    disp_uop_o[1].sq  = sq_tail_i + sq_idx_t'(v0 && is_st[0]);
    disp_mask_o[0] = mask_now;
    disp_mask_o[1] = mask_now;
    if (fire[0] && is_br[0]) disp_mask_o[1][ckpt_id] = 1'b1;
  end

  assign disp_valid_o  = fire;
  assign disp_iq_o     = fire & needs_iq;
  assign disp_ld_o     = fire & is_ld;
  assign disp_st_o     = fire & is_st;
  assign disp_pd_old_o = pd_old;

  assign ckpt_we_o   = ckpt_we;
  assign ckpt_id_o   = ckpt_id;
  assign ckpt_slot_o = ckpt_slot;

`ifndef SYNTHESIS
  a_x0_never_allocated : assert property (@(posedge clk) disable iff (!rst_n)
    (fire[0] && wr[0] |-> (uop_i[0].rd != '0) && (pd_new[0] != '0)) and
    (fire[1] && wr[1] |-> (uop_i[1].rd != '0) && (pd_new[1] != '0)))
    else $error("rename: x0 was given a physical register");
  a_slots_in_order : assert property (@(posedge clk) disable iff (!rst_n)
    fire[1] && uop_valid_i[0] |-> fire[0])
    else $error("rename: slot 1 left before slot 0");
`endif

endmodule : rename
