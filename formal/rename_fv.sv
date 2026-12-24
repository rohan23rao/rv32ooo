// Formal wrapper for rename: free list, map table, checkpoints and dispatch
// rules together, on a small configuration.
//
// The instruction stream, the completion order, the branch outcomes, commits
// and flushes are free inputs, restricted only to what the rest of the core
// can do. The wrapper keeps a queue of what was renamed and a committed map,
// and works out the speculative map by replaying the queue in order.
//
//   p_new_not_*      an allocated register is in neither the committed map
//                    nor any instruction in flight, nor given out twice
//   p_x0             register 0 is never allocated
//   p_sources        every source lookup is what in-order renaming gives,
//                    pairs included, also after mispredicts and flushes
//   p_old            so is the register that commit will free
//   p_no_leak        the free count is what the queue says it is

module rename_fv
  import ooo_pkg::*;
(
  input logic                  clk,
  input logic [1:0]            in_valid,
  input logic [1:0][4:0]       in_rd, in_rs1, in_rs2,
  input logic [1:0]            in_wr, in_br,
  input logic [2:0]            in_iq_free,
  input logic [1:0]            in_commit,       // how many, 0 to 2
  input logic                  in_resolve,      // a branch resolves
  input logic [ROB_W-1:0]      in_which,        // this one
  input logic                  in_wrong,
  input logic                  in_flush,
  input wake_t [2:0]           in_wake,
  input areg_t                 any_a,           // the assertions hold for all of these
  input logic [ROB_W-1:0]      any_i
);

  localparam int unsigned N = ROB_ENTRIES;

  // ---- reset ----
  logic rst_n = 1'b0;
  always_ff @(posedge clk) rst_n <= 1'b1;

  // ---- what has been renamed ----
  typedef struct packed {
    logic  wr;
    logic  br;          // branch not resolved yet
    ckpt_t ckpt;
    areg_t rd;
    preg_t pd;
    preg_t old;
  } ent_t;
  ent_t             q [N];
  logic [ROB_W:0]   cnt;                       // q[0] is the oldest
  preg_t            cmap [32];

  // ---- device ----
  uop_t [1:0]       uop;
  logic [1:0]       fire, disp_valid, disp_iq, disp_ld, disp_st, rdy1, rdy2;
  iq_uop_t [1:0]    disp;
  br_mask_t [1:0]   mask;
  preg_t [1:0]      pd_old;
  logic             ckpt_we, ckpt_slot;
  ckpt_t            ckpt_id, br_ckpt;
  commit_t [1:0]    commit;
  br_res_t          br;
  ghr_t             g0, g1;
  ras_ptr_t         r0;
  pc_t              t0;
  logic [1:0]       n_commit;
  logic             resolve;

  always_comb begin
    for (int s = 0; s < 2; s++) begin
      uop[s]       = '0;
      uop[s].fu    = in_br[s] ? FU_BR : FU_ALU;
      uop[s].is_br = in_br[s];
      uop[s].rd    = in_rd[s];
      uop[s].wr    = in_wr[s] && (in_rd[s] != 5'd0);
      uop[s].rs1   = in_rs1[s];
      uop[s].rs2   = in_rs2[s];
    end
    // commit in order, never past a branch that has not resolved
    n_commit = 2'd0;
    if ((in_commit >= 2'd1) && (cnt >= 1) && !q[0].br) n_commit = 2'd1;
    if ((in_commit == 2'd2) && (cnt >= 2) && !q[0].br && !q[1].br) n_commit = 2'd2;
    for (int s = 0; s < 2; s++) begin
      commit[s]        = '0;
      commit[s].valid  = (n_commit > 2'(s));
      commit[s].wr     = q[s].wr;
      commit[s].rd     = q[s].rd;
      commit[s].pd     = q[s].pd;
      commit[s].pd_old = q[s].old;
    end
    resolve       = in_resolve && ({1'b0, in_which} < cnt) && q[in_which].br;
    br            = '0;
    br.valid      = resolve;
    br.mispredict = resolve && in_wrong;
    br.ckpt       = q[in_which].ckpt;
  end

  rename dut (
    .clk, .rst_n,
    .uop_valid_i (in_valid), .uop_i (uop), .uop_fire_o (fire),
    .rob_free_i ((ROB_W + 1)'(N) - cnt), .rob_empty_i (cnt == '0),
    .iq_free_i ({1'b0, in_iq_free[$clog2(IQ_ENTRIES + 1)-2:0]}),
    .lq_free_i ('1), .sq_free_i ('1),
    .rob_tail_i ('0), .lq_tail_i ('0), .sq_tail_i ('0),
    .disp_valid_o (disp_valid), .disp_iq_o (disp_iq), .disp_ld_o (disp_ld),
    .disp_st_o (disp_st), .disp_uop_o (disp), .disp_rdy1_o (rdy1), .disp_rdy2_o (rdy2),
    .disp_mask_o (mask), .disp_pd_old_o (pd_old),
    .ckpt_we_o (ckpt_we), .ckpt_id_o (ckpt_id), .ckpt_slot_o (ckpt_slot),
    .wake_i (in_wake), .commit_i (commit), .br_i (br), .flush_i (in_flush),
    .br_ghr_o (g0), .br_pht_idx_o (g1), .br_ras_ptr_o (r0), .br_ras_top_o (t0)
  );

  // ---- the queue ----
  ent_t           qn [N];
  logic [ROB_W:0] cn, keep;
  always_comb begin
    for (int i = 0; i < N; i++) qn[i] = q[i];
    if (resolve) qn[in_which].br = 1'b0;
    keep = cnt;
    if (br.mispredict) keep = {1'b0, in_which} + 1'b1;
    for (int s = 0; s < 2; s++) begin
      if (disp_valid[s]) begin
        qn[keep[ROB_W-1:0]] = '{wr: disp[s].wr, br: in_br[s], ckpt: disp[s].ckpt,
                                rd: in_rd[s], pd: disp[s].pd, old: pd_old[s]};
        keep = keep + 1'b1;
      end
    end
    cn = keep;
  end
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      cnt <= '0;
      for (int i = 0; i < 32; i++) cmap[i] <= preg_t'(i);
    end else begin
      for (int i = 0; i < N; i++) q[i] <= (i + int'(n_commit) < N) ? qn[i + int'(n_commit)] : '0;
      cnt <= in_flush ? '0 : cn - (ROB_W + 1)'(n_commit);
      for (int s = 0; s < 2; s++)
        if (commit[s].valid && commit[s].wr) cmap[commit[s].rd] <= commit[s].pd;
    end
  end

  // ---- in-order renaming, from the queue ----
  function automatic preg_t look(input areg_t a);
    preg_t p;
    p = cmap[a];
    for (int i = 0; i < N; i++)
      if ((i < int'(cnt)) && q[i].wr && (q[i].rd == a)) p = q[i].pd;
    return p;
  endfunction

  logic [1:0][PREG_W-1:0] w1, w2, wo;
  logic [ROB_W:0]         writers;
  always_comb begin
    w1[0] = look(in_rs1[0]); w2[0] = look(in_rs2[0]); wo[0] = look(in_rd[0]);
    w1[1] = look(in_rs1[1]); w2[1] = look(in_rs2[1]); wo[1] = look(in_rd[1]);
    if (fire[0] && uop[0].wr) begin
      if (in_rs1[1] == in_rd[0]) w1[1] = disp[0].pd;
      if (in_rs2[1] == in_rd[0]) w2[1] = disp[0].pd;
      if (in_rd[1]  == in_rd[0]) wo[1] = disp[0].pd;
    end
    writers = '0;
    for (int i = 0; i < N; i++) if ((i < int'(cnt)) && q[i].wr) writers = writers + 1'b1;
  end


  for (genvar s = 0; s < 2; s++) begin : gen_slot
    always_comb begin
      if (rst_n && fire[s]) begin
        p_src1: assert (disp[s].ps1 == w1[s]);
        p_src2: assert (disp[s].ps2 == w2[s]);
        if (uop[s].wr) begin
          p_old:          assert (pd_old[s] == wo[s]);
          p_x0:           assert (disp[s].pd != '0);
          p_new_not_arch: assert (disp[s].pd != cmap[any_a]);
          p_new_not_live: assert (!(({1'b0, any_i} < cnt) && q[any_i].wr
                                    && (q[any_i].pd == disp[s].pd)));
        end
      end
    end
  end

  always_comb begin
    if (rst_n) begin
      if (fire[0] && fire[1] && uop[0].wr && uop[1].wr)
        p_pair_differs: assert (disp[0].pd != disp[1].pd);
      p_no_leak: assert (int'(dut.fl_cnt) == (NPHYS - 32) - int'(writers));
      // the interesting cases are reachable
      c_empty_list:   cover (dut.fl_cnt == '0);
      c_restore:      cover (br.mispredict && (writers >= 3));
      c_same_dest:    cover (&fire && &in_wr && (in_rd[0] == in_rd[1]) && (in_rd[0] != 0));
      c_commit_with_mispredict: cover (br.mispredict && (n_commit == 2'd2));
      c_last_ckpt:    cover ((dut.u_ckpt.valid_q == '1) && br.mispredict);
    end
  end

  // ---- how the queue relates to the state inside ----
  // Not of interest by themselves. With these the properties above are
  // inductive, so they hold for any number of cycles.

  // the map after the n oldest instructions
  function automatic preg_t look_n(input int n, input areg_t a);
    preg_t p;
    p = cmap[a];
    for (int i = 0; i < N; i++) if ((i < n) && q[i].wr && (q[i].rd == a)) p = q[i].pd;
    return p;
  endfunction

  localparam int unsigned D = NPHYS - 32;
  localparam int unsigned P = $clog2(D) + 1;
  logic [P-1:0]        wr_before [N+1];         // writers among the n oldest
  logic [CKPTS-1:0]    br_before [N+1];         // checkpoints of open branches
  always_comb begin
    wr_before[0] = '0;
    br_before[0] = '0;
    for (int i = 0; i < N; i++) begin
      wr_before[i+1] = wr_before[i] + P'((i < int'(cnt)) && q[i].wr);
      br_before[i+1] = br_before[i];
      if ((i < int'(cnt)) && q[i].br) br_before[i+1][q[i].ckpt] = 1'b1;
    end
  end

  wire [P-1:0] fl_c = dut.u_free_list.commit_q;
  wire [P-1:0] fl_h = dut.u_free_list.head_q;

  always_comb begin
    if (rst_n) begin
      i_cnt:   assert (cnt <= (ROB_W + 1)'(N));
      i_head:  assert (P'(fl_h - fl_c) == wr_before[N]);
      i_x0:    assert (cmap[0] == '0);
      i_valid: assert (dut.u_ckpt.valid_q == br_before[N]);
      i_sys:   assert (!dut.sys_q);
    end
  end
  for (genvar a = 1; a < 32; a++) begin : gen_a
    always_comb begin
      if (rst_n) begin
        i_cmap: assert (dut.u_map.commit_q[a] == cmap[a]);
        i_spec: assert (dut.u_map.spec_q[a] == look(areg_t'(a)));
      end
    end
  end
  // an instruction leaves with one mask bit per older branch still open
  logic [CKPTS-1:0] open_now;
  always_comb begin
    open_now = br_before[N];
    if (resolve) open_now[br.ckpt] = 1'b0;
    if (rst_n && fire[0]) p_mask0: assert (mask[0] == open_now);
    if (fire[0] && in_br[0]) open_now[ckpt_id] = 1'b1;
    if (rst_n && fire[1]) p_mask1: assert (mask[1] == open_now);
  end
  // every register is in one place: committed map or free-list queue
  for (genvar x = 0; x < D; x++) begin : gen_x
    for (genvar y = x + 1; y < D; y++) begin : gen_y
      always_comb if (rst_n) i_mm: assert (dut.u_free_list.mem_q[x] != dut.u_free_list.mem_q[y]);
    end
    for (genvar a = 0; a < 32; a++) begin : gen_b
      always_comb if (rst_n) i_ma: assert (dut.u_free_list.mem_q[x] != cmap[a]);
    end
  end
  for (genvar a = 0; a < 32; a++) begin : gen_c
    for (genvar b = a + 1; b < 32; b++) begin : gen_d
      always_comb if (rst_n) i_cc: assert (cmap[a] != cmap[b]);
    end
  end
  for (genvar i = 0; i < N; i++) begin : gen_q
    wire here = rst_n && (i < int'(cnt));
    always_comb begin
      if (here && q[i].wr) begin
        i_rd:  assert (q[i].rd != 5'd0);
        i_pd:  assert (q[i].pd == dut.u_free_list.mem_q[(P-1)'(fl_c + wr_before[i])]);
        i_old: assert (q[i].old == look_n(i, q[i].rd));
      end
      if (here && q[i].br) begin
        i_dup:   assert (!br_before[i][q[i].ckpt]);
        i_older: assert (dut.u_ckpt.older_q[q[i].ckpt] == br_before[i]);
        i_ch:    assert (dut.u_free_list.ckpt_q[q[i].ckpt] == P'(fl_c + wr_before[i+1]));
      end
    end
    for (genvar a = 1; a < 32; a++) begin : gen_cm
      always_comb if (here && q[i].br)
        i_cm: assert (dut.u_map.ckpt_q[q[i].ckpt][a] == look_n(i + 1, areg_t'(a)));
    end
  end

endmodule : rename_fv
