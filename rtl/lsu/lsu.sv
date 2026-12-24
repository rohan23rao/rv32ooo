// Load/store unit: load queue, store queue, forwarding, D-cache port.
//
// Memory order is conservative. A load waits until every older store has its
// address; it then either takes its value from the youngest older store to
// the same bytes or reads the cache. No load is ever wrong, so there is no
// ordering violation to detect and nothing to replay.
//
// A load:
//   X    the address unit writes the address into the load queue
//   M0   the oldest load that may go is picked, sent to the cache, and
//        compared with the store queue. If none in the queue may go, the
//        load in X takes this step in the same cycle.
//   M1   the cache answers: a hit or a forward broadcasts the tag, a miss
//        puts the load back to wait for the refill
//   M2   the value is written to the register file
//
// A store writes address and data into the store queue in X. After it
// commits, it goes to the cache in program order. It leaves the queue when
// the cache has written it, so there is no moment when neither has it.
//
// Three cases when an older store overlaps a load:
//   covers all its bytes     forward from the store queue
//   covers some of them      wait until that store is in the cache
//   none                     read the cache

module lsu
  import ooo_pkg::*;
#(
  localparam int unsigned LCNT_W = $clog2(LQ_ENTRIES + 1),
  localparam int unsigned SCNT_W = $clog2(SQ_ENTRIES + 1)
) (
  input  logic              clk,
  input  logic              rst_n,

  // dispatch
  output logic [LCNT_W-1:0] lq_free_o,
  output logic [SCNT_W-1:0] sq_free_o,
  output lq_idx_t           lq_tail_o,
  output sq_idx_t           sq_tail_o,
  input  logic [1:0]        disp_ld_i,
  input  logic [1:0]        disp_st_i,
  input  iq_uop_t [1:0]     disp_uop_i,
  input  br_mask_t [1:0]    disp_mask_i,
  input  logic              ckpt_we_i,
  input  ckpt_t             ckpt_id_i,
  input  logic              ckpt_slot_i,

  // address unit
  input  logic              agu_valid_i,
  input  iq_uop_t           agu_uop_i,
  input  br_mask_t          agu_mask_i,
  input  logic [31:0]       agu_addr_i,
  input  logic [31:0]       agu_base_i,     // addr = base + uop.imm
  input  logic [31:0]       agu_data_i,

  output logic              st_done_o,
  output rob_idx_t          st_rob_o,
  output exc_t              exc_o,

  // load result
  output wake_t             wake_o,
  output wb_t               wb_o,

  input  commit_t [1:0]     commit_i,
  input  br_res_t           br_i,
  input  logic              flush_i,

  // D-cache
  output logic              dc_req_valid_o,
  input  logic              dc_ld_ready_i,
  input  logic              dc_st_ready_i,
  output logic              dc_req_we_o,
  output logic [31:2]       dc_req_addr_o,
  output logic [31:0]       dc_req_wdata_o,
  output logic [3:0]        dc_req_be_o,
  output logic              dc_s1_kill_o,     // load in M1 does not want a refill
  input  logic              dc_resp_hit_i,    // valid in M1
  input  logic [31:0]       dc_resp_data_i,
  input  logic              dc_store_done_i
);

  localparam int unsigned NL = LQ_ENTRIES;
  localparam int unsigned NS = SQ_ENTRIES;

  typedef logic [NS-1:0] sq_mask_t;

  // ---- load queue ----
  logic [NL-1:0] l_valid_q, l_addr_v_q, l_busy_q, l_done_q, l_blk_q;
  logic [31:0]   l_addr_q  [NL];
  logic [2:0]    l_f3_q    [NL];
  logic          l_wr_q    [NL];
  preg_t         l_pd_q    [NL];
  rob_idx_t      l_rob_q   [NL];
  br_mask_t      l_mask_q  [NL];
  sq_mask_t      l_older_q [NL];   // older stores still in the store queue
  sq_mask_t      l_wait_q  [NL];   // of those, the ones without an address
  sq_idx_t       l_stail_q [NL];   // store queue tail at dispatch
  sq_idx_t       l_bidx_q  [NL];   // store a blocked load waits for

  // ---- store queue ----
  logic [NS-1:0] s_valid_q, s_addr_v_q, s_cmt_q;
  logic [31:2]   s_addr_q  [NS];
  logic [3:0]    s_be_q    [NS];
  logic [31:0]   s_data_q  [NS];
  br_mask_t      s_mask_q  [NS];

  lq_idx_t       l_head_q, l_tail_q;
  sq_idx_t       s_head_q, s_tail_q, s_cptr_q;   // cptr: next store to commit
  lq_idx_t       l_ckpt_q [CKPTS];
  sq_idx_t       s_ckpt_q [CKPTS];

  logic          s_sent_q;         // the head store is in the cache pipeline
  logic          mispredict;
  assign mispredict = br_i.valid && br_i.mispredict;

  // ---- dispatch ----
  always_comb begin
    lq_free_o = LCNT_W'(NL);
    sq_free_o = SCNT_W'(NS);
    for (int i = 0; i < NL; i++) lq_free_o -= LCNT_W'(l_valid_q[i]);
    for (int i = 0; i < NS; i++) sq_free_o -= SCNT_W'(s_valid_q[i]);
  end
  assign lq_tail_o = l_tail_q;
  assign sq_tail_o = s_tail_q;

  lq_idx_t l_tail_s1, l_tail_s2;
  sq_idx_t s_tail_s1, s_tail_s2;
  assign l_tail_s1 = l_tail_q  + lq_idx_t'(disp_ld_i[0]);
  assign l_tail_s2 = l_tail_s1 + lq_idx_t'(disp_ld_i[1]);
  assign s_tail_s1 = s_tail_q  + sq_idx_t'(disp_st_i[0]);
  assign s_tail_s2 = s_tail_s1 + sq_idx_t'(disp_st_i[1]);

  // ---- address unit ----
  logic        a_st, a_ld, a_mis;
  logic [3:0]  a_be;
  logic [31:0] a_wdata;

  always_comb begin
    unique case (agu_uop_i.funct3[1:0])
      2'b00: begin
        a_mis   = 1'b0;
        a_be    = 4'b0001 << agu_addr_i[1:0];
        a_wdata = {4{agu_data_i[7:0]}};
      end
      2'b01: begin
        a_mis   = agu_addr_i[0];
        a_be    = agu_addr_i[1] ? 4'b1100 : 4'b0011;
        a_wdata = {2{agu_data_i[15:0]}};
      end
      default: begin
        a_mis   = (agu_addr_i[1:0] != 2'b00);
        a_be    = 4'b1111;
        a_wdata = agu_data_i;
      end
    endcase
  end
  assign a_ld = agu_valid_i && (agu_uop_i.fu == FU_LD);
  assign a_st = agu_valid_i && (agu_uop_i.fu == FU_ST);

  // a misaligned access never leaves the queue: it traps when it is oldest
  assign exc_o = '{valid: agu_valid_i && a_mis, rob: agu_uop_i.rob,
                   cause: a_st ? EXC_STORE_MISALIGNED : EXC_LOAD_MISALIGNED,
                   tval: agu_addr_i};
  assign st_done_o = a_st && !a_mis;
  assign st_rob_o  = agu_uop_i.rob;

  // ---- stores that lose something this cycle ----
  sq_mask_t s_freed, s_got_addr;
  always_comb begin
    s_freed    = '0;
    s_got_addr = '0;
    if (dc_store_done_i) s_freed[s_head_q] = 1'b1;
    if (a_st) s_got_addr[agu_uop_i.sq] = 1'b1;
  end

  // ---- M0: pick a load ----
  // A load whose address is on its way into the queue goes straight on when
  // none in the queue can: M0 is then the same cycle as X.
  logic [NL-1:0]    l_cand, l_cand_hi;
  logic             pick_v, go_direct, sel_v;
  lq_idx_t          pick, sel;

  always_comb begin
    for (int i = 0; i < NL; i++) begin
      l_cand[i] = l_valid_q[i] && l_addr_v_q[i] && !l_busy_q[i] && !l_done_q[i] && !l_blk_q[i]
               && (l_wait_q[i] == '0);
      l_cand_hi[i] = l_cand[i] && (lq_idx_t'(i) >= l_head_q);
    end
    // oldest first: from the head up, then the wrapped part
    pick_v = |l_cand;
    pick   = '0;
    for (int i = NL - 1; i >= 0; i--) if (l_cand[i]) pick = lq_idx_t'(i);
    if (|l_cand_hi)
      for (int i = NL - 1; i >= 0; i--) if (l_cand_hi[i]) pick = lq_idx_t'(i);
  end

  assign go_direct = !pick_v && a_ld && !a_mis && (l_wait_q[agu_uop_i.lq] == '0);
  assign sel_v     = pick_v || go_direct;
  assign sel       = pick_v ? pick : agu_uop_i.lq;

  logic [31:0] p_addr;
  logic [2:0]  p_f3;
  logic [3:0]  p_be;
  assign p_addr = pick_v ? l_addr_q[pick] : agu_addr_i;
  assign p_f3   = l_f3_q[sel];
  always_comb begin
    unique case (p_f3[1:0])
      2'b00:   p_be = 4'b0001 << p_addr[1:0];
      2'b01:   p_be = p_addr[1] ? 4'b1100 : 4'b0011;
      default: p_be = 4'b1111;
    endcase
  end

  // ---- M0: youngest older store to the same bytes ----
  sq_mask_t     ovl, ovl_lo, same_word;
  logic         ovl_v;
  sq_idx_t      ovl_idx;
  always_comb begin
    for (int k = 0; k < NS; k++) begin
      // the load in X is compared before its address is added up
      same_word[k] = pick_v ? (s_addr_q[k] == l_addr_q[pick][31:2])
                            : sum_eq(agu_base_i, agu_uop_i.imm, {s_addr_q[k], agu_addr_i[1:0]});
      ovl[k] = l_older_q[sel][k] && s_valid_q[k] && same_word[k] && ((s_be_q[k] & p_be) != 4'd0);
      ovl_lo[k] = ovl[k] && (sq_idx_t'(k) < l_stail_q[sel]);
    end
    // youngest first: down from the tail the load saw, then the wrapped part
    ovl_v   = |ovl;
    ovl_idx = '0;
    for (int k = 0; k < NS; k++) if (ovl[k]) ovl_idx = sq_idx_t'(k);
    if (|ovl_lo)
      for (int k = 0; k < NS; k++) if (ovl_lo[k]) ovl_idx = sq_idx_t'(k);
  end
  logic        fwd_full;
  assign fwd_full = ovl_v && ((s_be_q[ovl_idx] & p_be) == p_be);

  // ---- cache port: loads first, unless the store queue is full ----
  logic st_req, ld_go, st_go;
  assign st_req = s_valid_q[s_head_q] && s_cmt_q[s_head_q] && !s_sent_q;
  assign ld_go  = sel_v && dc_ld_ready_i && !(st_req && (sq_free_o == '0));
  assign st_go  = st_req && dc_st_ready_i && !ld_go;

  assign dc_req_valid_o = ld_go || st_go;
  assign dc_req_we_o    = !ld_go;
  assign dc_req_addr_o  = ld_go ? p_addr[31:2] : s_addr_q[s_head_q];
  assign dc_req_wdata_o = s_data_q[s_head_q];
  assign dc_req_be_o    = s_be_q[s_head_q];

  // ---- M1 ----
  logic        m1_valid_q, m1_fwd_q, m1_part_q, m1_wr_q;
  lq_idx_t     m1_lq_q;
  logic [1:0]  m1_off_q;
  logic [2:0]  m1_f3_q;
  preg_t       m1_pd_q;
  rob_idx_t    m1_rob_q;
  br_mask_t    m1_mask_q;
  sq_idx_t     m1_bidx_q;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) m1_valid_q <= 1'b0;
    else        m1_valid_q <= ld_go && !br_kill(br_i, l_mask_q[sel]) && !flush_i;
  end
  always_ff @(posedge clk) begin // no-reset: qualified by m1_valid_q
    if (ld_go) begin
      m1_lq_q    <= sel;
      m1_fwd_q   <= fwd_full;
      m1_part_q  <= ovl_v && !fwd_full;
      m1_bidx_q  <= ovl_idx;
      m1_off_q   <= p_addr[1:0];
      m1_f3_q    <= p_f3;
      m1_wr_q    <= l_wr_q[sel];
      m1_pd_q    <= l_pd_q[sel];
      m1_rob_q   <= l_rob_q[sel];
      m1_mask_q  <= br_clear(br_i, l_mask_q[sel]);
    end
  end

  logic m1_live, m1_ok;
  assign m1_live      = m1_valid_q && !br_kill(br_i, m1_mask_q) && !flush_i;
  assign m1_ok        = m1_live && !m1_part_q && (m1_fwd_q || dc_resp_hit_i);
  assign dc_s1_kill_o = !m1_live || m1_fwd_q || m1_part_q;

  // align and extend; a forwarded word goes the same way as a cache word
  logic [31:0] m1_word, m1_shift, m1_data;
  // The store may have left the queue since the search, but its data is still
  // in the entry: a new store writes it three cycles after dispatch at the
  // earliest.
  assign m1_word  = m1_fwd_q ? s_data_q[m1_bidx_q] : dc_resp_data_i;
  assign m1_shift = m1_word >> {m1_off_q, 3'b000};
  always_comb begin
    unique case (m1_f3_q)
      3'b000:  m1_data = {{24{m1_shift[7]}}, m1_shift[7:0]};
      3'b001:  m1_data = {{16{m1_shift[15]}}, m1_shift[15:0]};
      3'b100:  m1_data = {24'd0, m1_shift[7:0]};
      3'b101:  m1_data = {16'd0, m1_shift[15:0]};
      default: m1_data = m1_shift;
    endcase
  end

  assign wake_o = '{valid: m1_ok && m1_wr_q, pd: m1_pd_q};

  // ---- M2 ----
  // Reaches the register file whatever resolves in the meantime: a register
  // freed by a kill in this cycle is not handed out again before the next.
  logic        m2_valid_q, m2_wr_q;
  preg_t       m2_pd_q;
  rob_idx_t    m2_rob_q;
  logic [31:0] m2_data_q;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) m2_valid_q <= 1'b0;
    else        m2_valid_q <= m1_ok;
  end
  always_ff @(posedge clk) begin // no-reset: qualified by m2_valid_q
    if (m1_valid_q) begin
      m2_wr_q   <= m1_wr_q;
      m2_pd_q   <= m1_pd_q;
      m2_rob_q  <= m1_rob_q;
      m2_data_q <= m1_data;
    end
  end
  assign wb_o = '{valid: m2_valid_q, wr: m2_wr_q, pd: m2_pd_q, rob: m2_rob_q, data: m2_data_q};

  // ---- queue pointers ----
  logic [1:0] n_ld_cmt, n_st_cmt;
  assign n_ld_cmt = {1'b0, commit_i[0].valid && commit_i[0].is_ld}
                  + {1'b0, commit_i[1].valid && commit_i[1].is_ld};
  assign n_st_cmt = {1'b0, commit_i[0].valid && commit_i[0].is_st}
                  + {1'b0, commit_i[1].valid && commit_i[1].is_st};

  lq_idx_t l_head_d;
  sq_idx_t s_cptr_d;
  assign l_head_d = l_head_q + lq_idx_t'(n_ld_cmt);
  assign s_cptr_d = s_cptr_q + sq_idx_t'(n_st_cmt);

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      l_head_q <= '0;
      l_tail_q <= '0;
      s_head_q <= '0;
      s_tail_q <= '0;
      s_cptr_q <= '0;
      s_sent_q <= 1'b0;
    end else begin
      l_head_q <= l_head_d;
      s_cptr_q <= s_cptr_d;
      if (dc_store_done_i) s_head_q <= s_head_q + sq_idx_t'(1);
      s_sent_q <= (s_sent_q || st_go) && !dc_store_done_i;
      // committed stores survive a flush, everything else goes
      if (flush_i) begin
        l_tail_q <= l_head_d;
        s_tail_q <= s_cptr_d;
      end else if (mispredict) begin
        l_tail_q <= l_ckpt_q[br_i.ckpt];
        s_tail_q <= s_ckpt_q[br_i.ckpt];
      end else begin
        l_tail_q <= l_tail_s2;
        s_tail_q <= s_tail_s2;
      end
    end
  end

  always_ff @(posedge clk) begin // no-reset: written before the branch can resolve
    if (ckpt_we_i) begin
      l_ckpt_q[ckpt_id_i] <= ckpt_slot_i ? l_tail_s2 : l_tail_s1;
      s_ckpt_q[ckpt_id_i] <= ckpt_slot_i ? s_tail_s2 : s_tail_s1;
    end
  end

  // ---- load queue entries ----
  // Older stores as a load entering now sees them.
  sq_mask_t older_now, wait_now;
  assign older_now = s_valid_q & ~s_freed;
  assign wait_now  = older_now & ~s_addr_v_q & ~s_got_addr;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      l_valid_q  <= '0;
      l_addr_v_q <= '0;
      l_busy_q   <= '0;
      l_done_q   <= '0;
      l_blk_q    <= '0;
    end else begin
      if (a_ld && !a_mis) l_addr_v_q[agu_uop_i.lq] <= 1'b1;
      if (ld_go) l_busy_q[sel] <= 1'b1;
      if (m1_valid_q) begin
        l_busy_q[m1_lq_q] <= 1'b0;
        if (m1_ok) l_done_q[m1_lq_q] <= 1'b1;
        // wait for the store, unless it left while this load was in M1
        if (m1_part_q && !s_freed[m1_bidx_q]) l_blk_q[m1_lq_q] <= 1'b1;
      end
      for (int i = 0; i < NL; i++)
        if (l_blk_q[i] && s_freed[l_bidx_q[i]]) l_blk_q[i] <= 1'b0;

      // free at commit, kill, then allocate
      if (n_ld_cmt != 2'd0) l_valid_q[l_head_q] <= 1'b0;
      if (n_ld_cmt == 2'd2) l_valid_q[l_head_q + lq_idx_t'(1)] <= 1'b0;
      for (int i = 0; i < NL; i++)
        if (br_kill(br_i, l_mask_q[i])) l_valid_q[i] <= 1'b0;
      for (int s = 0; s < 2; s++) begin
        if (disp_ld_i[s]) begin
          l_valid_q[disp_uop_i[s].lq]  <= 1'b1;
          l_addr_v_q[disp_uop_i[s].lq] <= 1'b0;
          l_busy_q[disp_uop_i[s].lq]   <= 1'b0;
          l_done_q[disp_uop_i[s].lq]   <= 1'b0;
          l_blk_q[disp_uop_i[s].lq]    <= 1'b0;
        end
      end
      if (flush_i) l_valid_q <= '0;
    end
  end

  always_ff @(posedge clk) begin // no-reset: qualified by l_valid_q
    for (int unsigned i = 0; i < NL; i++) begin
      if (br_i.valid) l_mask_q[i] <= br_clear(br_i, l_mask_q[i]);
      l_older_q[i] <= l_older_q[i] & ~s_freed;
      l_wait_q[i]  <= l_wait_q[i] & ~s_got_addr;
      if (a_ld && (agu_uop_i.lq == lq_idx_t'(i))) l_addr_q[i] <= agu_addr_i;
      if (m1_valid_q && m1_part_q && (m1_lq_q == lq_idx_t'(i))) l_bidx_q[i] <= m1_bidx_q;
      for (int s = 0; s < 2; s++) begin
        if (disp_ld_i[s] && (disp_uop_i[s].lq == lq_idx_t'(i))) begin
          l_f3_q[i]    <= disp_uop_i[s].funct3;
          l_wr_q[i]    <= disp_uop_i[s].wr;
          l_pd_q[i]    <= disp_uop_i[s].pd;
          l_rob_q[i]   <= disp_uop_i[s].rob;
          l_mask_q[i]  <= disp_mask_i[s];
          l_stail_q[i] <= disp_uop_i[s].sq;
          l_older_q[i] <= older_now;
          l_wait_q[i]  <= wait_now;
          // a store in slot 0 is older than a load in slot 1
          if ((s == 1) && disp_st_i[0]) begin
            l_older_q[i][disp_uop_i[0].sq] <= 1'b1;
            l_wait_q[i][disp_uop_i[0].sq]  <= 1'b1;
          end
        end
      end
    end
  end

  // ---- store queue entries ----
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      s_valid_q  <= '0;
      s_addr_v_q <= '0;
      s_cmt_q    <= '0;
    end else begin
      if (a_st) s_addr_v_q[agu_uop_i.sq] <= 1'b1;
      if (n_st_cmt != 2'd0) s_cmt_q[s_cptr_q] <= 1'b1;
      if (n_st_cmt == 2'd2) s_cmt_q[s_cptr_q + sq_idx_t'(1)] <= 1'b1;
      for (int k = 0; k < NS; k++) begin
        if (s_freed[k] || br_kill(br_i, s_mask_q[k])) s_valid_q[k] <= 1'b0;
        if (flush_i && !s_cmt_q[k]
            && !((n_st_cmt != 2'd0) && (sq_idx_t'(k) == s_cptr_q))
            && !((n_st_cmt == 2'd2) && (sq_idx_t'(k) == s_cptr_q + sq_idx_t'(1))))
          s_valid_q[k] <= 1'b0;
      end
      for (int s = 0; s < 2; s++) begin
        if (disp_st_i[s]) begin
          s_valid_q[disp_uop_i[s].sq]  <= 1'b1;
          s_addr_v_q[disp_uop_i[s].sq] <= 1'b0;
          s_cmt_q[disp_uop_i[s].sq]    <= 1'b0;
        end
      end
    end
  end

  always_ff @(posedge clk) begin // no-reset: qualified by s_valid_q
    for (int unsigned k = 0; k < NS; k++) begin
      if (br_i.valid) s_mask_q[k] <= br_clear(br_i, s_mask_q[k]);
      if (a_st && (agu_uop_i.sq == sq_idx_t'(k))) begin
        s_addr_q[k] <= agu_addr_i[31:2];
        s_be_q[k]   <= a_be;
        s_data_q[k] <= a_wdata;
      end
      for (int s = 0; s < 2; s++)
        if (disp_st_i[s] && (disp_uop_i[s].sq == sq_idx_t'(k))) s_mask_q[k] <= disp_mask_i[s];
    end
  end

  logic unused;
  assign unused = ^agu_mask_i;

`ifndef SYNTHESIS
  a_store_committed : assert property (@(posedge clk) disable iff (!rst_n)
    dc_req_valid_o && dc_req_we_o |-> s_valid_q[s_head_q] && s_cmt_q[s_head_q])
    else $error("lsu: a store went to the cache before it committed");
  a_load_waits : assert property (@(posedge clk) disable iff (!rst_n)
    ld_go |-> ((l_older_q[sel] & s_valid_q & ~s_addr_v_q) == '0))
    else $error("lsu: a load passed a store with an unknown address");
  a_store_has_addr : assert property (@(posedge clk) disable iff (!rst_n)
    st_go |-> s_addr_v_q[s_head_q])
    else $error("lsu: a committed store has no address");
  a_lq_room : assert property (@(posedge clk) disable iff (!rst_n)
    int'(disp_ld_i[0]) + int'(disp_ld_i[1]) <= int'(lq_free_o))
    else $error("lsu: load queue overflow");
  a_sq_room : assert property (@(posedge clk) disable iff (!rst_n)
    int'(disp_st_i[0]) + int'(disp_st_i[1]) <= int'(sq_free_o))
    else $error("lsu: store queue overflow");
`endif

endmodule : lsu
