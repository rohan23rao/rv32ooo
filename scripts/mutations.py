"""RTL mutations, each with the test that has to fail when it is applied.

file, the text to replace (exactly one occurrence), the replacement, and the
test: "unit <name>", "isa", "traps", or "random <configuration> <programs>".
"""

FL = "rtl/rename/free_list.sv"
MAP = "rtl/rename/map_table.sv"
REN = "rtl/rename/rename.sv"
CKPT = "rtl/rename/branch_ckpt.sv"
IQ = "rtl/issue/issue_queue.sv"
EX = "rtl/exec/execute.sv"
DIV = "rtl/exec/div.sv"
LSU = "rtl/lsu/lsu.sv"
ROB = "rtl/commit/rob.sv"
FRONT = "rtl/frontend/frontend.sv"
RAS = "rtl/frontend/ras.sv"
DC = "rtl/mem/dcache.sv"

MUTATIONS = [
    # ---- rename ----
    dict(name="free-the-new-register", file=REN, test="random default 40",
         why="commit frees the register it just wrote instead of the old one",
         find=".free_preg_i  ({commit_i[1].pd_old, commit_i[0].pd_old})",
         replace=".free_preg_i  ({commit_i[1].pd, commit_i[0].pd})"),
    dict(name="no-pair-check", file=MAP, test="unit map_table",
         why="slot 1 reads the map without looking at slot 0's destination",
         find="if (first_i && (rs1_i[1] == rd_i[0])) ps1_o[1]    = pd_i[0];", replace=""),
    dict(name="pair-same-destination", file=MAP, test="unit map_table",
         why="both slots write the same register; slot 1 frees the wrong one",
         find="if (first_i && (rd_i[1]  == rd_i[0])) pd_old_o[1] = pd_i[0];", replace=""),
    dict(name="free-list-not-restored", file=FL, test="unit free_list",
         why="registers taken on the wrong path are never given back",
         find="else if (restore_i) head_q <= ckpt_q[restore_id_i];", replace=""),
    dict(name="checkpoint-one-slot-late", file=MAP, test="unit map_table",
         why="a branch in slot 0 checkpoints the map after slot 1",
         find="ckpt_q[c] <= ckpt_slot_i ? map_s2 : map_s1;", replace="ckpt_q[c] <= map_s2;"),
    dict(name="slot1-misses-branch", file=REN, test="random default 40",
         why="slot 1 does not carry the mask bit of the branch in slot 0",
         find="if (fire[0] && is_br[0]) disp_mask_o[1][ckpt_id] = 1'b1;", replace=""),
    dict(name="nested-checkpoint-leaks", file=CKPT, test="random default 100",
         why="a mispredict does not free the checkpoints of younger branches",
         find="if (br_kill(br_i, older_q[c])) valid_now[c] = 1'b0;", replace=";"),
    # ---- issue ----
    dict(name="issue-on-one-operand", file=IQ, test="unit issue_queue",
         why="the second source is not waited for",
         find="req  = valid_q & rdy1_q & rdy2_q;", replace="req  = valid_q & rdy1_q;"),
    dict(name="killed-entry-stays", file=IQ, test="unit issue_queue",
         why="a mispredict leaves killed instructions in the queue",
         find="if (gnt[i] || br_kill(br_i, mask_q[i])) valid_q[i] <= 1'b0;",
         replace="if (gnt[i]) valid_q[i] <= 1'b0;"),
    dict(name="youngest-first", file=IQ, test="unit issue_queue",
         why="a new entry is marked older than the ones already there",
         find="if (disp_valid_i[1]) age_q[i][idx1] <= 1'b0;",
         replace="if (disp_valid_i[1]) age_q[i][idx1] <= 1'b1;"),
    # ---- execute ----
    dict(name="killed-divide-wakes", file=EX, test="random default 100",
         why="a killed divide finishes, writes its register and wakes a consumer",
         find="(br_kill(br_o, d_mask_q) || flush_i)", replace="flush_i"),
    dict(name="killed-multiply-writes", file=EX, test="random default 200",
         why="a multiply killed in its second stage still writes back",
         find="m4_valid_q <= m3_valid_q && !br_kill(br_o, m3_mask_q) && !flush_i;",
         replace="m4_valid_q <= m3_valid_q;"),
    dict(name="no-bypass-from-port-1", file=EX, test="isa",
         why="back-to-back results of ALU 1 are read from the register file",
         find="for (int w = 0; w < 2; w++)\n        if (wb[w].valid",
         replace="for (int w = 0; w < 1; w++)\n        if (wb[w].valid"),
    dict(name="divide-by-zero-sign", file=DIV, test="unit div",
         why="the all-ones quotient of a divide by zero is negated",
         find="neg_quo_q <= (a_neg != b_neg) && (b_i != '0);",
         replace="neg_quo_q <= (a_neg != b_neg);"),
    # ---- memory ----
    dict(name="forward-from-oldest", file=LSU, test="unit lsu",
         why="of two matching stores the older one is forwarded",
         find="for (int k = 0; k < NS; k++) if (ovl_lo[k]) ovl_idx = sq_idx_t'(k);",
         replace="for (int k = NS - 1; k >= 0; k--) if (ovl_lo[k]) ovl_idx = sq_idx_t'(k);"),
    dict(name="load-passes-unknown-store", file=LSU, test="unit lsu",
         why="a load goes although an older store has no address yet",
         find="&& (l_wait_q[i] == '0);", replace=";"),
    dict(name="direct-load-passes-store", file=LSU, test="unit lsu",
         why="a load goes straight from the address unit past a store with no address",
         find="!pick_v && a_ld && !a_mis && (l_wait_q[agu_uop_i.lq] == '0);",
         replace="!pick_v && a_ld && !a_mis;"),
    dict(name="direct-compare-drops-carry", file="rtl/pkg/ooo_pkg.sv", test="unit lsu",
         why="the address compare without a carry chain forgets the carry",
         find="return (a ^ b ^ k ^ carry) == '0;", replace="return (a ^ b ^ k) == '0;"),
    dict(name="partial-overlap-forwards", file=LSU, test="unit lsu",
         why="a store that covers only part of a load is forwarded",
         find="assign fwd_full = ovl_v && ((s_be_q[ovl_idx] & p_be) == p_be);",
         replace="assign fwd_full = ovl_v;"),
    dict(name="flush-drops-committed-store", file=LSU, test="traps",
         why="an exception also clears stores that had committed",
         find="if (flush_i && !s_cmt_q[k]\n", replace="if (flush_i\n"),
    dict(name="store-overtakes-missing-load", file=DC, test="random default 100",
         why="the bug the random programs found: a store enters behind a load that misses",
         find="assign st_ready_o  = (state_q == IDLE) && !s1_valid_q;",
         replace="assign st_ready_o  = ld_ready_o;"),
    # ---- commit ----
    dict(name="commit-past-exception", file=ROB, test="traps",
         why="the second instruction of a pair retires although it trapped",
         find="&& (cnt_q > CNT_W'(1)) && done_q[head1] && !exc_q[head1];",
         replace="&& (cnt_q > CNT_W'(1)) && (done_q[head1] || exc_q[head1]);"),
    dict(name="youngest-exception-wins", file=ROB, test="random default 100",
         why="a younger exception found later replaces the held older one",
         find="if (exc_mem_i.valid && (!exc_x_d.valid || older(exc_mem_i.rob, exc_x_d.rob, head_q)))",
         replace="if (exc_mem_i.valid)"),
    dict(name="mispredict-beats-exception", file=FRONT, test="random default 200",
         why="in the same cycle, a younger mispredict redirects fetch instead of the trap",
         find="    if (flush_i) begin\n      redirect_pc = flush_pc_i;\n    end else if (br_redirect) begin",
         replace="    if (flush_i && !br_redirect) begin\n      redirect_pc = flush_pc_i;\n    end else if (br_redirect) begin"),
    # ---- front end ----
    dict(name="wrong-path-decode-kept", file=FRONT, test="isa",
         why="a mispredict leaves the decoded wrong-path pair waiting for rename",
         find="else if (flush_i || br_redirect) d_valid_q <= 2'b00;",
         replace="else if (flush_i) d_valid_q <= 2'b00;"),
    dict(name="return-stack-not-repaired", file=RAS, test="unit ras",
         why="a mispredict restores the pointer but not the top entry",
         find="stack_q[restore_ptr_i] <= restore_top_i;", replace=";"),
]
