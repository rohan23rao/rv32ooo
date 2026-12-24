// Functional coverage: one counter per corner case, sampled every cycle.
// scripts/run_random.py adds the counts of all runs up and fails on a bin
// that stayed empty, unless it is listed there as unreachable.

module coverage
  import ooo_pkg::*;
(
  input logic clk,
  input logic rst_n,
  input logic dump_i
);

  import "DPI-C" context function void dut_cover(input string name, input longint count);

`define CORE ooo_tb.dut.u_core
`define FE   ooo_tb.dut.u_core.u_frontend
`define REN  ooo_tb.dut.u_core.u_rename
`define ROB  ooo_tb.dut.u_core.u_rob
`define EXEC ooo_tb.dut.u_core.u_exec
`define LSU  ooo_tb.dut.u_core.u_lsu
`define DC   ooo_tb.dut.u_dcache
`define IC   ooo_tb.dut.u_icache

  logic misp;
  assign misp = `CORE.br.valid && `CORE.br.mispredict;

  // helpers that need a loop
  logic [LQ_ENTRIES-1:0] waiting;
  logic                  younger_same, passes_load;
  always_comb begin
    younger_same = 1'b0;
    passes_load  = 1'b0;
    for (int i = 0; i < LQ_ENTRIES; i++) begin
      waiting[i] = (`LSU.l_wait_q[i] != '0);
      if (`LSU.l_valid_q[i] && !`LSU.l_done_q[i] && !`LSU.l_busy_q[i] &&
          (lq_idx_t'(lq_idx_t'(i) - `LSU.l_head_q) < lq_idx_t'(`LSU.sel - `LSU.l_head_q)))
        passes_load = 1'b1;
    end
    for (int k = 0; k < SQ_ENTRIES; k++)
      if (`LSU.s_valid_q[k] && `LSU.s_addr_v_q[k] && !`LSU.l_older_q[`LSU.sel][k]
          && (`LSU.s_addr_q[k] == `LSU.p_addr[31:2])) younger_same = 1'b1;
  end

  localparam int unsigned BINS = 107;
  logic [BINS-1:0] hit;
  longint          count_q [BINS];

  // rename.pair_dep_rs1
  assign hit[0] = `REN.fire[1] && `REN.fire[0] && `REN.wr[0] && (`CORE.dec_uop[1].rs1 == `CORE.dec_uop[0].rd);
  // rename.pair_dep_rs2
  assign hit[1] = `REN.fire[1] && `REN.fire[0] && `REN.wr[0] && (`CORE.dec_uop[1].rs2 == `CORE.dec_uop[0].rd);
  // rename.pair_same_rd
  assign hit[2] = (&(`REN.fire & `REN.wr)) && (`CORE.dec_uop[1].rd == `CORE.dec_uop[0].rd);
  // rename.branch_slot0
  assign hit[3] = `REN.fire[0] && `REN.is_br[0];
  // rename.branch_slot1
  assign hit[4] = `REN.fire[1] && `REN.is_br[1];
  // rename.two_branches
  assign hit[5] = (&`CORE.dec_valid) && (&`REN.is_br) && `REN.fire[0];
  // rename.no_checkpoint
  assign hit[6] = `CORE.dec_valid[0] && `REN.is_br[0] && !`REN.ckpt_avail;
  // rename.checkpoint_freed_and_taken
  assign hit[7] = `CORE.br.valid && !`CORE.br.mispredict && `REN.ckpt_we;
  // rename.free_list_empty
  assign hit[8] = `REN.fl_cnt == '0;
  // rename.free_list_full
  assign hit[9] = int'(`REN.fl_cnt) == NPHYS - 32;
  // rename.free_and_alloc_near_empty
  assign hit[10] = (`REN.fl_cnt <= 2) && (|(`REN.fire & `REN.wr)) && `CORE.commit[0].valid && `CORE.commit[0].wr;
  // rename.csr_waits_for_drain
  assign hit[11] = `CORE.dec_valid[0] && `REN.is_sys[0] && !`CORE.rob_empty;
  // queue.rob_full
  assign hit[12] = `CORE.rob_free == '0;
  // queue.rob_empty
  assign hit[13] = `CORE.rob_empty;
  // queue.issue_queue_full
  assign hit[14] = `CORE.iq_free == '0;
  // queue.issue_queue_empty
  assign hit[15] = int'(`CORE.iq_free) == IQ_ENTRIES;
  // queue.load_queue_full
  assign hit[16] = `CORE.lq_free == '0;
  // queue.load_queue_empty
  assign hit[17] = int'(`CORE.lq_free) == LQ_ENTRIES;
  // queue.store_queue_full
  assign hit[18] = `CORE.sq_free == '0;
  // queue.store_queue_empty
  assign hit[19] = int'(`CORE.sq_free) == SQ_ENTRIES;
  // queue.fetch_buffer_full
  assign hit[20] = int'(`FE.u_fetch.fb_count) > FB_ENTRIES - 4;
  // queue.fetch_buffer_empty
  assign hit[21] = `FE.u_fetch.fb_count == '0;
  // queue.rob_wraps
  assign hit[22] = `ROB.cnt_q != '0 && `ROB.tail_q < `ROB.head_q;
  // issue.0_per_cycle
  assign hit[23] = $countones(`CORE.iss_valid) == 0;
  // issue.1_per_cycle
  assign hit[24] = $countones(`CORE.iss_valid) == 1;
  // issue.2_per_cycle
  assign hit[25] = $countones(`CORE.iss_valid) == 2;
  // issue.3_per_cycle
  assign hit[26] = $countones(`CORE.iss_valid) == 3;
  // issue.alu_loses_slot_to_late_result
  assign hit[27] = `CORE.late_slot && (|(`CORE.u_iq.req & `CORE.u_iq.p0_alu_q));
  // issue.divide_waits_for_multiply_slot
  assign hit[28] = (`EXEC.d_state_q == `EXEC.D_RUN) && `EXEC.div_done && `EXEC.mul_book;
  // issue.divide_waits_for_divider
  assign hit[29] = `CORE.div_busy && (|(`CORE.u_iq.req & `CORE.u_iq.p0_div_q));
  // commit.one
  assign hit[30] = `CORE.commit[0].valid && !`CORE.commit[1].valid;
  // commit.two
  assign hit[31] = `CORE.commit[1].valid;
  // trap.jump_misaligned
  assign hit[32] = `CORE.trap && (`CORE.trap_cause == 4'd0);
  // trap.illegal
  assign hit[33] = `CORE.trap && (`CORE.trap_cause == 4'd2);
  // trap.ebreak
  assign hit[34] = `CORE.trap && (`CORE.trap_cause == 4'd3);
  // trap.load_misaligned
  assign hit[35] = `CORE.trap && (`CORE.trap_cause == 4'd4);
  // trap.store_misaligned
  assign hit[36] = `CORE.trap && (`CORE.trap_cause == 4'd6);
  // trap.ecall
  assign hit[37] = `CORE.trap && (`CORE.trap_cause == 4'd11);
  // trap.mret
  assign hit[38] = `CORE.mret;
  // trap.older_found_after_younger
  assign hit[39] = (`CORE.exc_mem.valid && `ROB.exc_live.valid && (`ROB.exc_x_d.rob == `CORE.exc_mem.rob)) || (`CORE.exc_br.valid && `ROB.exc_live.valid && (`ROB.exc_x_d.rob == `CORE.exc_br.rob));
  // trap.killed_by_mispredict
  assign hit[40] = `ROB.exc_x_q.valid && !`ROB.exc_live.valid;
  // trap.with_mispredict
  assign hit[41] = `CORE.trap && misp;
  // mispredict.empty_issue_queue
  assign hit[42] = misp && (int'(`CORE.iq_free) == IQ_ENTRIES);
  // mispredict.full_issue_queue
  assign hit[43] = misp && (`CORE.iq_free == '0);
  // mispredict.full_rob
  assign hit[44] = misp && (`CORE.rob_free == '0);
  // mispredict.full_load_queue
  assign hit[45] = misp && (`CORE.lq_free == '0);
  // mispredict.full_store_queue
  assign hit[46] = misp && (`CORE.sq_free == '0);
  // mispredict.committed_stores
  assign hit[47] = misp && (|(`LSU.s_valid_q & `LSU.s_cmt_q));
  // mispredict.load_in_m1
  assign hit[48] = misp && (`LSU.m1_valid_q);
  // mispredict.multiply_in_x1
  assign hit[49] = misp && (`EXEC.x0_mul);
  // mispredict.multiply_in_x2
  assign hit[50] = misp && (`EXEC.m3_valid_q);
  // mispredict.multiply_in_x3
  assign hit[51] = misp && (`EXEC.m4_valid_q);
  // mispredict.divide_running
  assign hit[52] = misp && ((`EXEC.d_state_q == `EXEC.D_RUN) && !`EXEC.div_done);
  // mispredict.dcache_refill
  assign hit[53] = misp && (`DC.state_q != `DC.IDLE);
  // mispredict.icache_refill
  assign hit[54] = misp && (`IC.state_q != `IC.IDLE);
  // mispredict.icache_miss
  assign hit[55] = misp && (`FE.u_fetch.f1_miss);
  // trap.empty_issue_queue
  assign hit[56] = `CORE.trap && (int'(`CORE.iq_free) == IQ_ENTRIES);
  // trap.full_issue_queue
  assign hit[57] = `CORE.trap && (`CORE.iq_free == '0);
  // trap.full_rob
  assign hit[58] = `CORE.trap && (`CORE.rob_free == '0);
  // trap.full_load_queue
  assign hit[59] = `CORE.trap && (`CORE.lq_free == '0);
  // trap.full_store_queue
  assign hit[60] = `CORE.trap && (`CORE.sq_free == '0);
  // trap.committed_stores
  assign hit[61] = `CORE.trap && (|(`LSU.s_valid_q & `LSU.s_cmt_q));
  // trap.load_in_m1
  assign hit[62] = `CORE.trap && (`LSU.m1_valid_q);
  // trap.multiply_in_x1
  assign hit[63] = `CORE.trap && (`EXEC.x0_mul);
  // trap.multiply_in_x2
  assign hit[64] = `CORE.trap && (`EXEC.m3_valid_q);
  // trap.multiply_in_x3
  assign hit[65] = `CORE.trap && (`EXEC.m4_valid_q);
  // trap.divide_running
  assign hit[66] = `CORE.trap && ((`EXEC.d_state_q == `EXEC.D_RUN) && !`EXEC.div_done);
  // trap.dcache_refill
  assign hit[67] = `CORE.trap && (`DC.state_q != `DC.IDLE);
  // trap.icache_refill
  assign hit[68] = `CORE.trap && (`IC.state_q != `IC.IDLE);
  // trap.icache_miss
  assign hit[69] = `CORE.trap && (`FE.u_fetch.f1_miss);
  // kill.divide_waiting
  assign hit[70] = `EXEC.div_kill && (`EXEC.d_state_q == `EXEC.D_WAIT);
  // kill.divide_running
  assign hit[71] = `EXEC.div_kill && (`EXEC.d_state_q == `EXEC.D_RUN) && !`EXEC.div_done;
  // kill.divide_finished
  assign hit[72] = `EXEC.div_kill && ((`EXEC.d_state_q == `EXEC.D_BUS1) || (`EXEC.d_state_q == `EXEC.D_BUS2));
  // kill.load_in_m1
  assign hit[73] = `LSU.m1_valid_q && !`LSU.m1_live;
  // kill.nested_checkpoint
  assign hit[74] = misp && ($countones(`REN.u_ckpt.valid_q) > $countones(`REN.u_ckpt.valid_now) + 1);
  // forward.word_store_word_load
  assign hit[75] = `LSU.ld_go && `LSU.fwd_full && ($countones(`LSU.p_be) == 4) && ($countones(`LSU.s_be_q[`LSU.ovl_idx]) == 4);
  // forward.partial_half_store_word_load
  assign hit[76] = `LSU.ld_go && `LSU.ovl_v && !`LSU.fwd_full && ($countones(`LSU.p_be) == 4) && ($countones(`LSU.s_be_q[`LSU.ovl_idx]) == 2);
  // forward.partial_byte_store_word_load
  assign hit[77] = `LSU.ld_go && `LSU.ovl_v && !`LSU.fwd_full && ($countones(`LSU.p_be) == 4) && ($countones(`LSU.s_be_q[`LSU.ovl_idx]) == 1);
  // forward.word_store_half_load
  assign hit[78] = `LSU.ld_go && `LSU.fwd_full && ($countones(`LSU.p_be) == 2) && ($countones(`LSU.s_be_q[`LSU.ovl_idx]) == 4);
  // forward.half_store_half_load
  assign hit[79] = `LSU.ld_go && `LSU.fwd_full && ($countones(`LSU.p_be) == 2) && ($countones(`LSU.s_be_q[`LSU.ovl_idx]) == 2);
  // forward.partial_byte_store_half_load
  assign hit[80] = `LSU.ld_go && `LSU.ovl_v && !`LSU.fwd_full && ($countones(`LSU.p_be) == 2) && ($countones(`LSU.s_be_q[`LSU.ovl_idx]) == 1);
  // forward.word_store_byte_load
  assign hit[81] = `LSU.ld_go && `LSU.fwd_full && ($countones(`LSU.p_be) == 1) && ($countones(`LSU.s_be_q[`LSU.ovl_idx]) == 4);
  // forward.half_store_byte_load
  assign hit[82] = `LSU.ld_go && `LSU.fwd_full && ($countones(`LSU.p_be) == 1) && ($countones(`LSU.s_be_q[`LSU.ovl_idx]) == 2);
  // forward.byte_store_byte_load
  assign hit[83] = `LSU.ld_go && `LSU.fwd_full && ($countones(`LSU.p_be) == 1) && ($countones(`LSU.s_be_q[`LSU.ovl_idx]) == 1);
  // forward.several_matches
  assign hit[84] = `LSU.ld_go && ($countones(`LSU.ovl) > 1);
  // forward.from_committed_store
  assign hit[85] = `LSU.ld_go && `LSU.fwd_full && `LSU.s_cmt_q[`LSU.ovl_idx];
  // forward.younger_store_same_word
  assign hit[86] = `LSU.ld_go && younger_same;
  // forward.load_waits_for_address
  assign hit[87] = |(`LSU.l_valid_q & `LSU.l_addr_v_q & waiting);
  // forward.blocked_load_released
  assign hit[88] = |(`LSU.l_valid_q & `LSU.l_blk_q) && `CORE.dc_store_done_i;
  // lsu.load_after_store_same_pair
  assign hit[89] = `CORE.disp_st[0] && `CORE.disp_ld[1];
  // lsu.store_beats_load_when_full
  assign hit[90] = `LSU.sel_v && `LSU.st_go;
  // lsu.load_passes_older_load
  assign hit[91] = `LSU.ld_go && passes_load;
  // dcache.load_miss
  assign hit[92] = `DC.miss_o && !`DC.s1_we_q;
  // dcache.store_miss
  assign hit[93] = `DC.miss_o && `DC.s1_we_q;
  // dcache.dirty_eviction
  assign hit[94] = `DC.miss_o && `DC.valid_q[`DC.s1_set] && `DC.dirty_q[`DC.s1_set];
  // dcache.hit_under_miss
  assign hit[95] = (`DC.state_q != `DC.IDLE) && `DC.resp_hit_o;
  // icache.miss
  assign hit[96] = `IC.miss_o;
  // icache.miss_dropped
  assign hit[97] = `IC.s1_valid_q && !`IC.resp_hit_o && `IC.kill_i;
  // predict.jal_fixed_at_decode
  assign hit[98] = `FE.btb_we_d;
  // predict.return_fixed_at_decode
  assign hit[99] = `FE.dec_redirect && ((`FE.fix[0] && `FE.is_ret[0]) || (!`FE.fix[0] && `FE.is_ret[1]));
  // predict.jalr_wrong_target
  assign hit[100] = misp && `CORE.br.is_jalr;
  // predict.taken_was_not
  assign hit[101] = misp && !`CORE.br.is_jalr && !`CORE.br.taken;
  // predict.not_taken_was
  assign hit[102] = misp && !`CORE.br.is_jalr && `CORE.br.taken;
  // predict.two_return_stack_ops
  assign hit[103] = (&`FE.ras_op) && (&`FE.fb_valid) && `FE.load;
  // lsu.direct_from_address_unit
  assign hit[104] = `LSU.ld_go && `LSU.go_direct;
  // lsu.direct_forwards
  assign hit[105] = `LSU.ld_go && `LSU.go_direct && `LSU.fwd_full;
  // lsu.direct_loses_to_queue
  assign hit[106] = `LSU.pick_v && `LSU.a_ld && !`LSU.a_mis && (`LSU.l_wait_q[`LSU.agu_uop_i.lq] == '0);

  always_ff @(posedge clk) begin
    for (int i = 0; i < BINS; i++)
      if (!rst_n) count_q[i] <= 0;
      else        count_q[i] <= count_q[i] + 64'(hit[i]);
  end

  always @(posedge clk) begin
    if (dump_i) begin
      dut_cover("rename.pair_dep_rs1", count_q[0]);
      dut_cover("rename.pair_dep_rs2", count_q[1]);
      dut_cover("rename.pair_same_rd", count_q[2]);
      dut_cover("rename.branch_slot0", count_q[3]);
      dut_cover("rename.branch_slot1", count_q[4]);
      dut_cover("rename.two_branches", count_q[5]);
      dut_cover("rename.no_checkpoint", count_q[6]);
      dut_cover("rename.checkpoint_freed_and_taken", count_q[7]);
      dut_cover("rename.free_list_empty", count_q[8]);
      dut_cover("rename.free_list_full", count_q[9]);
      dut_cover("rename.free_and_alloc_near_empty", count_q[10]);
      dut_cover("rename.csr_waits_for_drain", count_q[11]);
      dut_cover("queue.rob_full", count_q[12]);
      dut_cover("queue.rob_empty", count_q[13]);
      dut_cover("queue.issue_queue_full", count_q[14]);
      dut_cover("queue.issue_queue_empty", count_q[15]);
      dut_cover("queue.load_queue_full", count_q[16]);
      dut_cover("queue.load_queue_empty", count_q[17]);
      dut_cover("queue.store_queue_full", count_q[18]);
      dut_cover("queue.store_queue_empty", count_q[19]);
      dut_cover("queue.fetch_buffer_full", count_q[20]);
      dut_cover("queue.fetch_buffer_empty", count_q[21]);
      dut_cover("queue.rob_wraps", count_q[22]);
      dut_cover("issue.0_per_cycle", count_q[23]);
      dut_cover("issue.1_per_cycle", count_q[24]);
      dut_cover("issue.2_per_cycle", count_q[25]);
      dut_cover("issue.3_per_cycle", count_q[26]);
      dut_cover("issue.alu_loses_slot_to_late_result", count_q[27]);
      dut_cover("issue.divide_waits_for_multiply_slot", count_q[28]);
      dut_cover("issue.divide_waits_for_divider", count_q[29]);
      dut_cover("commit.one", count_q[30]);
      dut_cover("commit.two", count_q[31]);
      dut_cover("trap.jump_misaligned", count_q[32]);
      dut_cover("trap.illegal", count_q[33]);
      dut_cover("trap.ebreak", count_q[34]);
      dut_cover("trap.load_misaligned", count_q[35]);
      dut_cover("trap.store_misaligned", count_q[36]);
      dut_cover("trap.ecall", count_q[37]);
      dut_cover("trap.mret", count_q[38]);
      dut_cover("trap.older_found_after_younger", count_q[39]);
      dut_cover("trap.killed_by_mispredict", count_q[40]);
      dut_cover("trap.with_mispredict", count_q[41]);
      dut_cover("mispredict.empty_issue_queue", count_q[42]);
      dut_cover("mispredict.full_issue_queue", count_q[43]);
      dut_cover("mispredict.full_rob", count_q[44]);
      dut_cover("mispredict.full_load_queue", count_q[45]);
      dut_cover("mispredict.full_store_queue", count_q[46]);
      dut_cover("mispredict.committed_stores", count_q[47]);
      dut_cover("mispredict.load_in_m1", count_q[48]);
      dut_cover("mispredict.multiply_in_x1", count_q[49]);
      dut_cover("mispredict.multiply_in_x2", count_q[50]);
      dut_cover("mispredict.multiply_in_x3", count_q[51]);
      dut_cover("mispredict.divide_running", count_q[52]);
      dut_cover("mispredict.dcache_refill", count_q[53]);
      dut_cover("mispredict.icache_refill", count_q[54]);
      dut_cover("mispredict.icache_miss", count_q[55]);
      dut_cover("trap.empty_issue_queue", count_q[56]);
      dut_cover("trap.full_issue_queue", count_q[57]);
      dut_cover("trap.full_rob", count_q[58]);
      dut_cover("trap.full_load_queue", count_q[59]);
      dut_cover("trap.full_store_queue", count_q[60]);
      dut_cover("trap.committed_stores", count_q[61]);
      dut_cover("trap.load_in_m1", count_q[62]);
      dut_cover("trap.multiply_in_x1", count_q[63]);
      dut_cover("trap.multiply_in_x2", count_q[64]);
      dut_cover("trap.multiply_in_x3", count_q[65]);
      dut_cover("trap.divide_running", count_q[66]);
      dut_cover("trap.dcache_refill", count_q[67]);
      dut_cover("trap.icache_refill", count_q[68]);
      dut_cover("trap.icache_miss", count_q[69]);
      dut_cover("kill.divide_waiting", count_q[70]);
      dut_cover("kill.divide_running", count_q[71]);
      dut_cover("kill.divide_finished", count_q[72]);
      dut_cover("kill.load_in_m1", count_q[73]);
      dut_cover("kill.nested_checkpoint", count_q[74]);
      dut_cover("forward.word_store_word_load", count_q[75]);
      dut_cover("forward.partial_half_store_word_load", count_q[76]);
      dut_cover("forward.partial_byte_store_word_load", count_q[77]);
      dut_cover("forward.word_store_half_load", count_q[78]);
      dut_cover("forward.half_store_half_load", count_q[79]);
      dut_cover("forward.partial_byte_store_half_load", count_q[80]);
      dut_cover("forward.word_store_byte_load", count_q[81]);
      dut_cover("forward.half_store_byte_load", count_q[82]);
      dut_cover("forward.byte_store_byte_load", count_q[83]);
      dut_cover("forward.several_matches", count_q[84]);
      dut_cover("forward.from_committed_store", count_q[85]);
      dut_cover("forward.younger_store_same_word", count_q[86]);
      dut_cover("forward.load_waits_for_address", count_q[87]);
      dut_cover("forward.blocked_load_released", count_q[88]);
      dut_cover("lsu.load_after_store_same_pair", count_q[89]);
      dut_cover("lsu.store_beats_load_when_full", count_q[90]);
      dut_cover("lsu.load_passes_older_load", count_q[91]);
      dut_cover("dcache.load_miss", count_q[92]);
      dut_cover("dcache.store_miss", count_q[93]);
      dut_cover("dcache.dirty_eviction", count_q[94]);
      dut_cover("dcache.hit_under_miss", count_q[95]);
      dut_cover("icache.miss", count_q[96]);
      dut_cover("icache.miss_dropped", count_q[97]);
      dut_cover("predict.jal_fixed_at_decode", count_q[98]);
      dut_cover("predict.return_fixed_at_decode", count_q[99]);
      dut_cover("predict.jalr_wrong_target", count_q[100]);
      dut_cover("predict.taken_was_not", count_q[101]);
      dut_cover("predict.not_taken_was", count_q[102]);
      dut_cover("predict.two_return_stack_ops", count_q[103]);
      dut_cover("lsu.direct_from_address_unit", count_q[104]);
      dut_cover("lsu.direct_forwards", count_q[105]);
      dut_cover("lsu.direct_loses_to_queue", count_q[106]);
    end
  end

endmodule : coverage
