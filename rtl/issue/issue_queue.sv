// Issue queue: 16 entries, unified, oldest first, three issue ports.
//
//   port 0   ALU, multiply, divide
//   port 1   ALU, branch, csr
//   port 2   address unit (loads and stores)
//
// The loop that has to close in one cycle:
//
//   ready bits -> select -> tag of the winner -> compare with every source
//              -> ready bits
//
// An ALU instruction broadcasts its destination in the cycle it is selected,
// so a consumer can be selected in the next one and meet the value on the
// bypass network. A multiply, a divide and a load broadcast later, timed so
// that the same holds.
//
// Entries do not move. Age is kept in a matrix: age_q[i][j] is set when
// entry j is older than entry i. A request wins when no older entry is
// requesting too.

module issue_queue
  import ooo_pkg::*;
#(
  localparam int unsigned N     = IQ_ENTRIES,
  localparam int unsigned IDX_W = $clog2(N),
  localparam int unsigned CNT_W = $clog2(N + 1)
) (
  input  logic              clk,
  input  logic              rst_n,

  output logic [CNT_W-1:0]  free_o,

  input  logic [1:0]        disp_valid_i,
  input  iq_uop_t [1:0]     disp_uop_i,
  input  logic [1:0]        disp_rdy1_i,
  input  logic [1:0]        disp_rdy2_i,
  input  br_mask_t [1:0]    disp_mask_i,

  // multiply or divide results that take port 0's result slot this cycle
  input  wake_t             late_wake_i,    // broadcast in place of an ALU
  input  logic              late_slot_i,    // slot taken, no ALU on port 0
  input  logic              div_busy_i,
  input  wake_t             load_wake_i,

  output logic [2:0]        iss_valid_o,
  output iq_uop_t [2:0]     iss_uop_o,
  output br_mask_t [2:0]    iss_mask_o,
  output wake_t [2:0]       wake_o,         // to the busy table

  input  br_res_t           br_i,
  input  logic              flush_i
);

  logic [N-1:0]     valid_q, rdy1_q, rdy2_q;
  iq_uop_t          uop_q  [N];
  br_mask_t         mask_q [N];
  logic [N-1:0]     age_q  [N];

  // ---- select ----
  logic [N-1:0]     req, req0, req1, req2, gnt0, gnt1, gnt2, gnt_all, gnt;

  // Every instruction is bound to a port when it enters, so the three selects
  // run side by side. Class and port are stored decoded.
  logic [N-1:0]     p0_alu_q, p0_mul_q, p0_div_q, p1_q, p2_q;

  // one request per port, oldest wins
  function automatic logic [N-1:0] oldest(logic [N-1:0] r, logic [N-1:0] age [N]);
    logic [N-1:0] g;
    for (int i = 0; i < N; i++) g[i] = r[i] && ((r & age[i]) == '0);
    return g;
  endfunction

  always_comb begin
    req  = valid_q & rdy1_q & rdy2_q;
    req0 = req & ((p0_alu_q & {N{!late_slot_i}}) | p0_mul_q | (p0_div_q & {N{!div_busy_i}}));
    gnt0 = oldest(req0, age_q);
    req1 = req & p1_q;
    gnt1 = oldest(req1, age_q);
    req2 = req & p2_q;
    gnt2 = oldest(req2, age_q);
    gnt_all = gnt0 | gnt1 | gnt2;
  end

  // In-order mode: nothing leaves while something older stays. If an older
  // entry is itself held back by this, whatever holds it back is older than
  // both, so one level of checking is enough.
  if (IN_ORDER_ISSUE) begin : gen_in_order
    always_comb begin
      for (int i = 0; i < N; i++)
        gnt[i] = gnt_all[i] && ((valid_q & ~gnt_all & age_q[i]) == '0);
    end
  end else begin : gen_ooo
    assign gnt = gnt_all;
  end

  logic [2:0][N-1:0] gnt_p;
  assign gnt_p[0] = gnt0 & gnt;
  assign gnt_p[1] = gnt1 & gnt;
  assign gnt_p[2] = gnt2 & gnt;

  // ---- payload ----
  always_comb begin
    for (int p = 0; p < 3; p++) begin
      iss_uop_o[p]  = '0;
      iss_mask_o[p] = '0;
      for (int i = 0; i < N; i++) begin
        if (gnt_p[p][i]) begin
          iss_uop_o[p]  = iss_uop_o[p]  | uop_q[i];
          iss_mask_o[p] = iss_mask_o[p] | mask_q[i];
        end
      end
      iss_valid_o[p] = (|gnt_p[p]) && !br_kill(br_i, iss_mask_o[p]) && !flush_i;
      iss_mask_o[p]  = br_clear(br_i, iss_mask_o[p]);
    end
  end

  // ---- wakeup ----
  // Not qualified with a kill. The consumers of an instruction being killed
  // are younger and die in the same cycle, and its register is marked busy
  // again when it is next allocated.
  always_comb begin
    if (late_slot_i) begin
      wake_o[0] = late_wake_i;
    end else begin
      wake_o[0].valid = (|(gnt_p[0] & p0_alu_q)) && iss_uop_o[0].wr;
      wake_o[0].pd    = iss_uop_o[0].pd;
    end
    wake_o[1].valid = (|gnt_p[1]) && iss_uop_o[1].wr;
    wake_o[1].pd    = iss_uop_o[1].pd;
    wake_o[2]       = load_wake_i;
  end

  function automatic logic woken(wake_t [2:0] w, preg_t p);
    logic m;
    m = 1'b0;
    for (int k = 0; k < 3; k++) m |= w[k].valid && (w[k].pd == p);
    return m;
  endfunction

  // ---- allocation: slot 0 from the bottom, slot 1 from the top ----
  logic [IDX_W-1:0] idx0, idx1;
  logic [CNT_W-1:0] used;
  always_comb begin
    idx0 = '0;
    idx1 = '0;
    used = '0;
    for (int i = N - 1; i >= 0; i--) if (!valid_q[i]) idx0 = IDX_W'(i);
    for (int i = 0; i < N; i++)      if (!valid_q[i]) idx1 = IDX_W'(i);
    for (int i = 0; i < N; i++)      used += CNT_W'(valid_q[i]);
  end
  // Room for dispatch, from a register. What is selected in this cycle only
  // counts as gone in the one after the next.
  logic [CNT_W-1:0] free_q;
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) free_q <= CNT_W'(N);
    else        free_q <= CNT_W'(N) - used - CNT_W'(disp_valid_i[0]) - CNT_W'(disp_valid_i[1]);
  end
  assign free_o = free_q;

  // ---- port binding ----
  // Branches and csr go to port 1, multiply and divide to port 0. An ALU
  // instruction goes to the port its partner does not use, or else to the one
  // with fewer instructions waiting (a cycle old).
  logic [1:0] to_p1;
  logic       p1_less_q;
  always_comb begin
    for (int s = 0; s < 2; s++)
      to_p1[s] = (disp_uop_i[s].fu == FU_BR) || (disp_uop_i[s].fu == FU_CSR) ||
                 ((disp_uop_i[s].fu == FU_ALU) && p1_less_q);
    if (disp_valid_i[0] && (disp_uop_i[1].fu == FU_ALU) && !is_mem(disp_uop_i[0].fu))
      to_p1[1] = !to_p1[0];
  end
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) p1_less_q <= 1'b0;
    else        p1_less_q <= $countones(valid_q & p1_q)
                           < $countones(valid_q & ~p1_q & ~p2_q);
  end

  function automatic logic is_mem(fu_t f);
    return (f == FU_LD) || (f == FU_ST);
  endfunction

  // ---- entries ----
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      valid_q <= '0;
    end else begin
      for (int i = 0; i < N; i++) begin
        if (gnt[i] || br_kill(br_i, mask_q[i])) valid_q[i] <= 1'b0;
      end
      if (disp_valid_i[0]) valid_q[idx0] <= 1'b1;
      if (disp_valid_i[1]) valid_q[idx1] <= 1'b1;
      if (flush_i) valid_q <= '0;
    end
  end

  always_ff @(posedge clk) begin // no-reset: qualified by valid_q
    for (int i = 0; i < N; i++) begin
      if (disp_valid_i[0] && (idx0 == IDX_W'(i))) begin
        uop_q[i]  <= disp_uop_i[0];
        p0_alu_q[i] <= (disp_uop_i[0].fu == FU_ALU) && !to_p1[0];
        p0_mul_q[i] <= (disp_uop_i[0].fu == FU_MUL);
        p0_div_q[i] <= (disp_uop_i[0].fu == FU_DIV);
        p1_q[i]     <= to_p1[0];
        p2_q[i]     <= is_mem(disp_uop_i[0].fu);
        mask_q[i] <= disp_mask_i[0];
        rdy1_q[i] <= disp_rdy1_i[0];
        rdy2_q[i] <= disp_rdy2_i[0];
        age_q[i]  <= valid_q;
      end else if (disp_valid_i[1] && (idx1 == IDX_W'(i))) begin
        uop_q[i]  <= disp_uop_i[1];
        p0_alu_q[i] <= (disp_uop_i[1].fu == FU_ALU) && !to_p1[1];
        p0_mul_q[i] <= (disp_uop_i[1].fu == FU_MUL);
        p0_div_q[i] <= (disp_uop_i[1].fu == FU_DIV);
        p1_q[i]     <= to_p1[1];
        p2_q[i]     <= is_mem(disp_uop_i[1].fu);
        mask_q[i] <= disp_mask_i[1];
        rdy1_q[i] <= disp_rdy1_i[1];
        rdy2_q[i] <= disp_rdy2_i[1];
        age_q[i]  <= valid_q | ({{(N-1){1'b0}}, disp_valid_i[0]} << idx0);
      end else begin
        if (br_i.valid) mask_q[i] <= br_clear(br_i, mask_q[i]);
        rdy1_q[i] <= rdy1_q[i] || woken(wake_o, uop_q[i].ps1);
        rdy2_q[i] <= rdy2_q[i] || woken(wake_o, uop_q[i].ps2);
        // a new entry is younger than this one
        if (disp_valid_i[0]) age_q[i][idx0] <= 1'b0;
        if (disp_valid_i[1]) age_q[i][idx1] <= 1'b0;
      end
    end
  end

`ifndef SYNTHESIS
  a_iq_room : assert property (@(posedge clk) disable iff (!rst_n)
    int'(disp_valid_i[0]) + int'(disp_valid_i[1]) <= int'(free_o))
    else $error("issue_queue: overflow");
  a_iq_onehot : assert property (@(posedge clk) disable iff (!rst_n)
    $onehot0(gnt_p[0]) && $onehot0(gnt_p[1]) && $onehot0(gnt_p[2]) &&
    ((gnt_p[0] & gnt_p[1]) == '0))
    else $error("issue_queue: an entry issued twice or a port issued two");
  a_iq_ready : assert property (@(posedge clk) disable iff (!rst_n)
    (gnt & ~(valid_q & rdy1_q & rdy2_q)) == '0)
    else $error("issue_queue: issued before the operands were ready");
  if (IN_ORDER_ISSUE) begin : gen_a_in_order
    for (genvar i = 0; i < N; i++) begin : gen_ent
      a_iq_in_order : assert property (@(posedge clk) disable iff (!rst_n)
        gnt[i] |-> ((valid_q & ~gnt & age_q[i]) == '0))
        else $error("issue_queue: issued past an older instruction");
    end
  end
`endif

endmodule : issue_queue
