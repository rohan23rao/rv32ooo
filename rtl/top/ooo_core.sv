// The core without its caches: everything between the two SRAM interfaces.
// This is the block that goes through place and route.

module ooo_core
  import ooo_pkg::*;
(
  input  logic              clk,
  input  logic              rst_n,

  // I-cache: request, answer in the next cycle
  output logic              ic_req_valid_o,
  input  logic              ic_req_ready_i,
  output logic [31:3]       ic_req_addr_o,
  output logic              ic_kill_o,
  input  logic              ic_resp_hit_i,
  input  logic [63:0]       ic_resp_data_i,
  input  logic              ic_miss_i,

  // D-cache
  output logic              dc_req_valid_o,
  input  logic              dc_ld_ready_i,
  input  logic              dc_st_ready_i,
  output logic              dc_req_we_o,
  output logic [31:2]       dc_req_addr_o,
  output logic [31:0]       dc_req_wdata_o,
  output logic [3:0]        dc_req_be_o,
  output logic              dc_s1_kill_o,
  input  logic              dc_resp_hit_i,
  input  logic [31:0]       dc_resp_data_i,
  input  logic              dc_store_done_i,
  input  logic              dc_miss_i
);

  localparam int unsigned ROB_CNT_W = $clog2(ROB_ENTRIES + 1);
  localparam int unsigned IQ_CNT_W  = $clog2(IQ_ENTRIES + 1);
  localparam int unsigned LQ_CNT_W  = $clog2(LQ_ENTRIES + 1);
  localparam int unsigned SQ_CNT_W  = $clog2(SQ_ENTRIES + 1);

  // front end to rename
  logic [1:0]        dec_valid, dec_fire;
  uop_t [1:0]        dec_uop;

  // branch resolution
  br_res_t           br;
  ghr_t              br_ghr, br_pht_idx;
  ras_ptr_t          br_ras_ptr;
  pc_t               br_ras_top;

  // dispatch
  logic [1:0]        disp_valid, disp_iq, disp_ld, disp_st, disp_rdy1, disp_rdy2;
  iq_uop_t [1:0]     disp_uop;
  br_mask_t [1:0]    disp_mask;
  preg_t [1:0]       disp_pd_old;
  logic              ckpt_we, ckpt_slot;
  ckpt_t             ckpt_id;

  // room and tails
  logic [ROB_CNT_W-1:0] rob_free;
  logic [IQ_CNT_W-1:0]  iq_free;
  logic [LQ_CNT_W-1:0]  lq_free;
  logic [SQ_CNT_W-1:0]  sq_free;
  logic                 rob_empty;
  rob_idx_t             rob_tail;
  lq_idx_t              lq_tail;
  sq_idx_t              sq_tail;

  // issue and results
  logic [2:0]        iss_valid;
  iq_uop_t [2:0]     iss_uop;
  br_mask_t [2:0]    iss_mask;
  wake_t [2:0]       wake;
  wake_t             late_wake, load_wake;
  logic              late_slot, div_busy;
  wb_t [1:0]         wb_x;
  wb_t               wb_load;
  logic              wb1_br;

  logic              agu_valid;
  iq_uop_t           agu_uop;
  br_mask_t          agu_mask;
  logic [31:0]       agu_addr, agu_base, agu_data;
  logic              st_done;
  rob_idx_t          st_rob;
  exc_t              exc_br, exc_mem;

  // commit
  commit_t [1:0]     commit;
  logic              flush, trap, mret;
  exc_cause_t        trap_cause;
  logic [31:0]       trap_tval;
  pc_t               trap_pc, trap_vec, mepc;
  rob_idx_t          rob_head;

  // csr
  logic              csr_valid, csr_rs1_zero;
  logic [2:0]        csr_funct3;
  logic [31:0]       csr_imm, csr_rs1, csr_rdata;

  frontend u_frontend (
    .clk, .rst_n,
    .ic_req_valid_o, .ic_req_ready_i, .ic_req_addr_o,
    .ic_resp_hit_i, .ic_resp_data_i, .ic_kill_o,
    .uop_valid_o  (dec_valid),
    .uop_o        (dec_uop),
    .uop_fire_i   (dec_fire),
    .flush_i      (flush),
    .flush_pc_i   (trap ? trap_vec : mepc),
    .br_i         (br),
    .br_ghr_i     (br_ghr),
    .br_pht_idx_i (br_pht_idx),
    .br_ras_ptr_i (br_ras_ptr),
    .br_ras_top_i (br_ras_top)
  );

  rename u_rename (
    .clk, .rst_n,
    .uop_valid_i   (dec_valid),
    .uop_i         (dec_uop),
    .uop_fire_o    (dec_fire),
    .rob_free_i    (rob_free),
    .rob_empty_i   (rob_empty),
    .iq_free_i     (iq_free),
    .lq_free_i     (lq_free),
    .sq_free_i     (sq_free),
    .rob_tail_i    (rob_tail),
    .lq_tail_i     (lq_tail),
    .sq_tail_i     (sq_tail),
    .disp_valid_o  (disp_valid),
    .disp_iq_o     (disp_iq),
    .disp_ld_o     (disp_ld),
    .disp_st_o     (disp_st),
    .disp_uop_o    (disp_uop),
    .disp_rdy1_o   (disp_rdy1),
    .disp_rdy2_o   (disp_rdy2),
    .disp_mask_o   (disp_mask),
    .disp_pd_old_o (disp_pd_old),
    .ckpt_we_o     (ckpt_we),
    .ckpt_id_o     (ckpt_id),
    .ckpt_slot_o   (ckpt_slot),
    .wake_i        (wake),
    .commit_i      (commit),
    .br_i          (br),
    .flush_i       (flush),
    .br_ghr_o      (br_ghr),
    .br_pht_idx_o  (br_pht_idx),
    .br_ras_ptr_o  (br_ras_ptr),
    .br_ras_top_o  (br_ras_top)
  );

  issue_queue u_iq (
    .clk, .rst_n,
    .free_o       (iq_free),
    .disp_valid_i (disp_iq),
    .disp_uop_i   (disp_uop),
    .disp_rdy1_i  (disp_rdy1),
    .disp_rdy2_i  (disp_rdy2),
    .disp_mask_i  (disp_mask),
    .late_wake_i  (late_wake),
    .late_slot_i  (late_slot),
    .div_busy_i   (div_busy),
    .load_wake_i  (load_wake),
    .iss_valid_o  (iss_valid),
    .iss_uop_o    (iss_uop),
    .iss_mask_o   (iss_mask),
    .wake_o       (wake),
    .br_i         (br),
    .flush_i      (flush)
  );

  execute u_exec (
    .clk, .rst_n,
    .iss_valid_i    (iss_valid),
    .iss_uop_i      (iss_uop),
    .iss_mask_i     (iss_mask),
    .late_wake_o    (late_wake),
    .late_slot_o    (late_slot),
    .div_busy_o     (div_busy),
    .wb_o           (wb_x),
    .wb_load_i      (wb_load),
    .agu_valid_o    (agu_valid),
    .agu_uop_o      (agu_uop),
    .agu_mask_o     (agu_mask),
    .agu_addr_o     (agu_addr),
    .agu_base_o     (agu_base),
    .agu_data_o     (agu_data),
    .br_o           (br),
    .wb1_br_o       (wb1_br),
    .exc_br_o       (exc_br),
    .csr_valid_o    (csr_valid),
    .csr_funct3_o   (csr_funct3),
    .csr_imm_o      (csr_imm),
    .csr_rs1_o      (csr_rs1),
    .csr_rs1_zero_o (csr_rs1_zero),
    .csr_rdata_i    (csr_rdata),
    .flush_i        (flush)
  );

  lsu u_lsu (
    .clk, .rst_n,
    .lq_free_o    (lq_free),
    .sq_free_o    (sq_free),
    .lq_tail_o    (lq_tail),
    .sq_tail_o    (sq_tail),
    .disp_ld_i    (disp_ld),
    .disp_st_i    (disp_st),
    .disp_uop_i   (disp_uop),
    .disp_mask_i  (disp_mask),
    .ckpt_we_i    (ckpt_we),
    .ckpt_id_i    (ckpt_id),
    .ckpt_slot_i  (ckpt_slot),
    .agu_valid_i  (agu_valid),
    .agu_uop_i    (agu_uop),
    .agu_mask_i   (agu_mask),
    .agu_addr_i   (agu_addr),
    .agu_base_i   (agu_base),
    .agu_data_i   (agu_data),
    .st_done_o    (st_done),
    .st_rob_o     (st_rob),
    .exc_o        (exc_mem),
    .wake_o       (load_wake),
    .wb_o         (wb_load),
    .commit_i     (commit),
    .br_i         (br),
    .flush_i      (flush),
    .dc_req_valid_o, .dc_ld_ready_i, .dc_st_ready_i, .dc_req_we_o, .dc_req_addr_o,
    .dc_req_wdata_o, .dc_req_be_o, .dc_s1_kill_o,
    .dc_resp_hit_i, .dc_resp_data_i, .dc_store_done_i
  );

  rob u_rob (
    .clk, .rst_n,
    .free_o        (rob_free),
    .empty_o       (rob_empty),
    .tail_o        (rob_tail),
    .disp_valid_i  (disp_valid),
    .disp_dec_i    (dec_uop),
    .disp_uop_i    (disp_uop),
    .disp_pd_old_i (disp_pd_old),
    .wb_i          ({wb_load, wb_x[1], wb_x[0]}),
    .wb1_br_i      (wb1_br),
    .st_done_i     (st_done),
    .st_rob_i      (st_rob),
    .exc_br_i      (exc_br),
    .exc_mem_i     (exc_mem),
    .br_i          (br),
    .commit_o      (commit),
    .flush_o       (flush),
    .trap_o        (trap),
    .trap_cause_o  (trap_cause),
    .trap_tval_o   (trap_tval),
    .trap_pc_o     (trap_pc),
    .mret_o        (mret),
    .head_o        (rob_head)
  );

  csr u_csr (
    .clk, .rst_n,
    .ex_valid_i      (csr_valid),
    .ex_funct3_i     (csr_funct3),
    .ex_imm_i        (csr_imm),
    .ex_rs1_i        (csr_rs1),
    .ex_rs1_zero_i   (csr_rs1_zero),
    .ex_rdata_o      (csr_rdata),
    .commit_i        (commit),
    .trap_i          (trap),
    .trap_cause_i    (trap_cause),
    .trap_tval_i     (trap_tval),
    .trap_pc_i       (trap_pc),
    .mret_i          (mret),
    .trap_vec_o      (trap_vec),
    .mepc_o          (mepc),
    .ev_mispredict_i (br.valid && br.mispredict),
    .ev_dmiss_i      (dc_miss_i),
    .ev_imiss_i      (ic_miss_i)
  );

  logic unused;
  assign unused = ^rob_head;

endmodule : ooo_core
