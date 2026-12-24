// Front end: fetch, prediction, decode, and the register that feeds rename.
//
// Decode corrects what it can without executing anything: a jal or a taken
// branch the BTB had no or a wrong target for, a return whose target is on
// the return stack, and a prediction on something that is not a branch. It
// then redirects fetch, from a register, so the wrong path lasts three groups
// and not until the branch has been executed.
//
// Redirect priority: commit (exception, mret), then branch, then decode.

module frontend
  import ooo_pkg::*;
(
  input  logic             clk,
  input  logic             rst_n,

  // I-cache
  output logic             ic_req_valid_o,
  input  logic             ic_req_ready_i,
  output logic [31:3]      ic_req_addr_o,
  input  logic             ic_resp_hit_i,
  input  logic [63:0]      ic_resp_data_i,
  output logic             ic_kill_o,

  // to rename
  output logic [1:0]       uop_valid_o,
  output uop_t [1:0]       uop_o,
  input  logic [1:0]       uop_fire_i,

  // commit redirect
  input  logic             flush_i,
  input  pc_t              flush_pc_i,

  // branch resolution, with the state its checkpoint held
  input  br_res_t          br_i,
  input  ghr_t             br_ghr_i,        // history before the branch
  input  ghr_t             br_pht_idx_i,
  input  ras_ptr_t         br_ras_ptr_i,
  input  pc_t              br_ras_top_i
);

  logic             br_redirect, dec_redirect, dec_fix, fix_q;
  pc_t              dec_redirect_pc;
  ghr_t             dec_redirect_ghr;

  logic [1:0]       fb_valid, fb_pop;
  fb_entry_t [1:0]  fb_data;

  assign br_redirect  = br_i.valid && br_i.mispredict;
  assign dec_redirect = fix_q && !flush_i && !br_redirect;

  // ---- fetch and prediction ----
  logic [31:3]      bp_grp;
  ghr_t             bp_ghr, bp_pht_idx;
  logic [1:0]       bp_hit, bp_cond, bp_taken;
  pc_t  [1:0]       bp_tgt;

  logic             redirect;
  pc_t              redirect_pc;
  ghr_t             redirect_ghr;

  assign redirect = flush_i || br_redirect || dec_redirect;
  always_comb begin
    redirect_pc  = dec_redirect_pc;
    redirect_ghr = dec_redirect_ghr;
    if (flush_i) begin
      redirect_pc = flush_pc_i;
    end else if (br_redirect) begin
      redirect_pc  = br_i.target;
      redirect_ghr = br_i.is_jalr ? br_ghr_i : {br_ghr_i[GHR_W-2:0], br_i.taken};
    end
  end

  fetch u_fetch (
    .clk, .rst_n,
    .redirect_i        (redirect),
    .redirect_pc_i     (redirect_pc),
    .redirect_ghr_we_i (!flush_i),
    .redirect_ghr_i    (redirect_ghr),
    .ic_req_valid_o, .ic_req_ready_i, .ic_req_addr_o,
    .ic_resp_hit_i, .ic_resp_data_i, .ic_kill_o,
    .bp_grp_o     (bp_grp),
    .bp_ghr_o     (bp_ghr),
    .bp_hit_i     (bp_hit),
    .bp_cond_i    (bp_cond),
    .bp_taken_i   (bp_taken),
    .bp_tgt_i     (bp_tgt),
    .bp_pht_idx_i (bp_pht_idx),
    .fb_valid_o   (fb_valid),
    .fb_data_o    (fb_data),
    .fb_pop_i     (fb_pop)
  );

  // the BTB learns taken branches and jalr at execution, jal at decode
  logic btb_we_x, btb_we_d;
  pc_t  btb_pc_d, btb_tgt_d;

  assign btb_we_x = br_i.valid && br_i.taken;

  bpred u_bpred (
    .clk, .rst_n,
    .grp_i       (bp_grp),
    .ghr_i       (bp_ghr),
    .hit_o       (bp_hit),
    .cond_o      (bp_cond),
    .taken_o     (bp_taken),
    .tgt_o       (bp_tgt),
    .pht_idx_o   (bp_pht_idx),
    .btb_we_i    (btb_we_x || btb_we_d),
    .btb_pc_i    (btb_we_x ? br_i.pc : btb_pc_d),
    .btb_tgt_i   (btb_we_x ? br_i.br_tgt : btb_tgt_d),
    .btb_cond_i  (btb_we_x && !br_i.is_jalr),
    .pht_we_i    (br_i.valid && !br_i.is_jalr),
    .pht_bank_i  (br_i.pc[2]),
    .pht_idx_i   (br_pht_idx_i),
    .pht_taken_i (br_i.taken)
  );

  // ---- decode ----
  uop_t [1:0] dec;
  logic [1:0] is_jal, is_cond, is_call, is_ret, ras_op;
  pc_t  [1:0] direct_tgt;
  logic [1:0] direct_ok;

  for (genvar s = 0; s < 2; s++) begin : gen_dec
    decode u_dec (
      .ent_i        (fb_data[s]),
      .uop_o        (dec[s]),
      .is_jal_o     (is_jal[s]),
      .is_cond_o    (is_cond[s]),
      .direct_tgt_o (direct_tgt[s]),
      .direct_ok_o  (direct_ok[s])
    );
    assign is_call[s] = fb_data[s].is_call;
    assign is_ret[s]  = fb_data[s].is_ret;
    assign ras_op[s]  = is_call[s] || is_ret[s];
  end

  // decode register: reloaded once both slots have gone to rename
  logic [1:0]  d_valid_q, d_left;
  uop_t [1:0]  d_q, d_d;
  logic [1:0]  take, d_wvalid;
  logic        load;

  assign d_left = d_valid_q & ~uop_fire_i;
  // what is in the fetch buffer while a redirect is pending is wrong path
  assign load   = (d_left == 2'b00) && !fix_q;

  // One return-stack operation per cycle; a second one waits its turn. So does
  // one behind an instruction that may still turn out to redirect fetch, which
  // keeps the target comparison out of the way of the stack.
  logic may_fix0;
  assign may_fix0 = fb_data[0].pred_taken || is_jal[0] || is_ret[0];
  assign take[0] = load && fb_valid[0];
  assign take[1] = load && fb_valid[1] && !((ras_op[0] || may_fix0) && ras_op[1]);

  // Per slot: what the next pc should have been, given what decode knows.
  logic [1:0] fix;
  pc_t  [1:0] fix_pc, link_pc;
  logic [1:0] taken_fixed;
  ras_ptr_t   ras_ptr, ras_ptr_after;
  pc_t        ras_top, ras_top_after, ret_pc;
  logic       ras_push, ras_pop;

  always_comb begin
    for (int s = 0; s < 2; s++) begin
      link_pc[s]     = fb_data[s].pc + pc_t'(1);
      fix[s]         = 1'b0;
      fix_pc[s]      = link_pc[s];
      taken_fixed[s] = fb_data[s].pred_taken;
      if (is_jal[s] || (is_cond[s] && fb_data[s].pred_taken)) begin
        fix[s]         = !fb_data[s].pred_taken || !direct_ok[s];
        fix_pc[s]      = direct_tgt[s];
        taken_fixed[s] = 1'b1;
      end else if (is_ret[s]) begin
        fix[s]         = !fb_data[s].pred_taken ||
                         !sum_eq({ras_top, 2'b00}, 32'd4, {fb_data[s].pred_tgt, 2'b00});
        fix_pc[s]      = ret_pc;
        taken_fixed[s] = 1'b1;
      end else if (!dec[s].is_br && fb_data[s].pred_taken) begin
        // the BTB hit on something that is not a branch
        fix[s]         = 1'b1;
        taken_fixed[s] = 1'b0;
      end
    end
  end

  assign d_wvalid[0] = take[0];
  assign d_wvalid[1] = take[1] && !fix[0];
  assign fb_pop      = {1'b0, take[0]} + {1'b0, take[1]};

  assign dec_fix          = (d_wvalid[0] && fix[0]) || (d_wvalid[1] && fix[1]);

  // Fetch is redirected in the next cycle: reading the buffer, decoding,
  // adding up the target and comparing it is a cycle's work.
  logic fix_jal_q;
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) fix_q <= 1'b0;
    else        fix_q <= dec_fix && !flush_i && !br_redirect;
  end
  always_ff @(posedge clk) begin // no-reset: qualified by fix_q
    if (|fix) begin
      dec_redirect_pc  <= fix[0] ? fix_pc[0] : fix_pc[1];
      dec_redirect_ghr <= fix[0]
        ? (is_cond[0] ? {dec[0].ghr[GHR_W-2:0], 1'b1} : dec[0].ghr)
        : (is_cond[1] ? {dec[1].ghr[GHR_W-2:0], 1'b1} : dec[1].ghr);
      fix_jal_q        <= fix[0] ? is_jal[0] : is_jal[1];
      btb_pc_d         <= fix[0] ? dec[0].pc : dec[1].pc;
    end
  end
  assign btb_we_d  = dec_redirect && fix_jal_q;
  assign btb_tgt_d = dec_redirect_pc;

  // ---- return stack ----
  // It holds the pc of the call. Adding one when it is used instead of when it
  // is pushed keeps the adder out of the path into the stack.
  assign ret_pc = ras_top + pc_t'(1);

  logic ras_slot1;
  assign ras_slot1 = !ras_op[0];
  assign ras_push  = !(flush_i || br_redirect) &&
                     ((take[0] && is_call[0]) || (take[1] && ras_slot1 && is_call[1]));
  assign ras_pop   = !(flush_i || br_redirect) &&
                     ((take[0] && is_ret[0]) || (take[1] && ras_slot1 && is_ret[1]));

  ras u_ras (
    .clk, .rst_n,
    .push_i        (ras_push),
    .pop_i         (ras_pop),
    .push_pc_i     (ras_slot1 ? fb_data[1].pc : fb_data[0].pc),
    .ptr_o         (ras_ptr),
    .top_o         (ras_top),
    .ptr_after_o   (ras_ptr_after),
    .top_after_o   (ras_top_after),
    .restore_i     (br_redirect && !flush_i),
    .restore_ptr_i (br_ras_ptr_i),
    .restore_top_i (br_ras_top_i)
  );

  always_comb begin
    d_d = dec;
    for (int s = 0; s < 2; s++) begin
      d_d[s].pred_taken = taken_fixed[s];
      d_d[s].pred_tgt   = fix[s] ? fix_pc[s] : fb_data[s].pred_tgt;
    end
    // slot 0 sees the stack before slot 1 touched it
    d_d[0].ras_ptr = ras_slot1 ? ras_ptr : ras_ptr_after;
    d_d[0].ras_top = ras_slot1 ? ras_top : ras_top_after;
    d_d[1].ras_ptr = ras_ptr_after;
    d_d[1].ras_top = ras_top_after;
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n)                      d_valid_q <= 2'b00;
    else if (flush_i || br_redirect) d_valid_q <= 2'b00;
    else if (load)                   d_valid_q <= d_wvalid;
    else                             d_valid_q <= d_left;
  end

  always_ff @(posedge clk) begin // no-reset: qualified by d_valid_q
    if (load) d_q <= d_d;
  end

  assign uop_valid_o = d_valid_q;
  assign uop_o       = d_q;

endmodule : frontend
