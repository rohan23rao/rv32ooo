// Execution cluster: register read, bypass, functional units, result buses.
//
//   issue register -> RR: register file and bypass -> operand register -> X
//
// A result is on its bus in X. It is written to the register file at the end
// of that cycle and, in the same cycle, bypassed into the operand registers
// of an instruction in RR. One level of bypass is therefore enough: a cycle
// later the register file has the value.
//
// Port 0 carries ALU 0, the multiplier and the divider on one result bus.
// The ALU result is there two cycles after selection. The other two book the
// bus: in the cycle they would have to be selected if they were ALU
// instructions, they block the ALU on port 0 and broadcast their tag.
//
//   multiply selected in t:   RR t+1   X1 t+2   X2 t+3   X3 t+4
//   books in t+1, broadcasts in t+2, on the bus in t+4

module execute
  import ooo_pkg::*;
(
  input  logic              clk,
  input  logic              rst_n,

  input  logic [2:0]        iss_valid_i,
  input  iq_uop_t [2:0]     iss_uop_i,
  input  br_mask_t [2:0]    iss_mask_i,

  // to the issue queue
  output wake_t             late_wake_o,
  output logic              late_slot_o,
  output logic              div_busy_o,

  // results. [2] comes from the load/store unit
  output wb_t [1:0]         wb_o,
  input  wb_t               wb_load_i,

  // address unit
  output logic              agu_valid_o,
  output iq_uop_t           agu_uop_o,
  output br_mask_t          agu_mask_o,
  output logic [31:0]       agu_addr_o,
  output logic [31:0]       agu_base_o,     // addr = base + uop.imm
  output logic [31:0]       agu_data_o,

  output br_res_t           br_o,
  output logic              wb1_br_o,       // wb_o[1] belongs to a branch
  output exc_t              exc_br_o,

  // csr
  output logic              csr_valid_o,
  output logic [2:0]        csr_funct3_o,
  output logic [31:0]       csr_imm_o,
  output logic [31:0]       csr_rs1_o,
  output logic              csr_rs1_zero_o,
  input  logic [31:0]       csr_rdata_i,

  input  logic              flush_i
);

  // ---- issue register, RR stage ----
  logic [2:0]     rr_valid_q;
  iq_uop_t [2:0]  rr_uop_q;
  br_mask_t [2:0] rr_mask_q;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) rr_valid_q <= '0;
    else        rr_valid_q <= iss_valid_i;
  end
  always_ff @(posedge clk) begin // no-reset: qualified by rr_valid_q
    for (int p = 0; p < 3; p++) begin
      if (iss_valid_i[p]) begin     // an idle port holds still
        rr_uop_q[p]  <= iss_uop_i[p];
        rr_mask_q[p] <= iss_mask_i[p];
      end
    end
  end

  preg_t [5:0]       raddr;
  logic  [5:0][31:0] rdata, src;
  wb_t   [1:0]       wb;

  always_comb begin
    for (int p = 0; p < 3; p++) begin
      raddr[2*p]   = rr_uop_q[p].ps1;
      raddr[2*p+1] = rr_uop_q[p].ps2;
    end
  end

  regfile u_rf (
    .clk,
    .raddr_i (raddr),
    .rdata_o (rdata),
    .we_i    ({wb_load_i.valid && wb_load_i.wr, wb[1].valid && wb[1].wr, wb[0].valid && wb[0].wr}),
    .waddr_i ({wb_load_i.pd, wb[1].pd, wb[0].pd}),
    .wdata_i ({wb_load_i.data, wb[1].data, wb[0].data})
  );

  // bypass from the two ALU buses
  always_comb begin
    for (int r = 0; r < 6; r++) begin
      src[r] = rdata[r];
      for (int w = 0; w < 2; w++)
        if (wb[w].valid && wb[w].wr && (wb[w].pd == raddr[r])) src[r] = wb[w].data;
    end
  end

  // ---- operand register, X stage ----
  logic [2:0]        x_valid_q;
  iq_uop_t [2:0]     x_uop_q;
  br_mask_t [2:0]    x_mask_q;
  logic [2:0][31:0]  x_a_q, x_b_q;
  logic [31:0]       x_mul_a_q, x_mul_b_q;
  logic              rr_mul;

  assign rr_mul = rr_valid_q[0] && (rr_uop_q[0].fu == FU_MUL);

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      x_valid_q <= '0;
    end else begin
      for (int p = 0; p < 3; p++)
        x_valid_q[p] <= rr_valid_q[p] && !br_kill(br_o, rr_mask_q[p]) && !flush_i;
    end
  end
  always_ff @(posedge clk) begin // no-reset: qualified by x_valid_q
    for (int p = 0; p < 3; p++) begin
      if (rr_valid_q[p]) begin
        x_uop_q[p]  <= rr_uop_q[p];
        x_mask_q[p] <= br_clear(br_o, rr_mask_q[p]);
      end
      if (rr_valid_q[p] && !((p == 0) && rr_mul)) begin
        x_a_q[p] <= rr_uop_q[p].op1_pc  ? {rr_uop_q[p].pc, 2'b00} : src[2*p];
        x_b_q[p] <= rr_uop_q[p].op2_imm ? rr_uop_q[p].imm         : src[2*p+1];
      end
    end
    // The multiplier has its own operands, so that it does not switch with
    // every ALU instruction, nor ALU 0 with a multiply.
    if (rr_mul) begin
      x_mul_a_q <= src[0];
      x_mul_b_q <= src[1];
    end
  end

  // Killed in this very cycle. Used where an effect would outlive the kill.
  logic [2:0] x_live;
  always_comb
    for (int p = 0; p < 3; p++)
      x_live[p] = x_valid_q[p] && !br_kill(br_o, x_mask_q[p]) && !flush_i;

  // ---- port 0: ALU 0 ----
  logic [31:0] alu0_y, alu1_y, mul_y, div_y;
  logic        x0_mul, x0_div, x0_alu;

  assign x0_mul = x_valid_q[0] && (x_uop_q[0].fu == FU_MUL);
  assign x0_div = x_valid_q[0] && (x_uop_q[0].fu == FU_DIV);
  assign x0_alu = x_valid_q[0] && (x_uop_q[0].fu == FU_ALU);

  alu u_alu0 (.op_i(x_uop_q[0].alu_op), .a_i(x_a_q[0]), .b_i(x_b_q[0]), .y_o(alu0_y));

  // ---- port 0: multiplier ----
  // Tag pipeline from selection: m1 in RR, m2 in X1 (books the bus), m3, m4.
  typedef struct packed {
    logic     wr;
    preg_t    pd;
    rob_idx_t rob;
  } tag_t;

  logic       m3_valid_q, m4_valid_q;
  br_mask_t   m3_mask_q, m4_mask_q;
  tag_t       m3_tag_q, m4_tag_q;

  mul u_mul (
    .clk,
    .en1_i    (x0_mul),
    .en2_i    (m3_valid_q),
    .funct3_i (x_uop_q[0].funct3),
    .a_i      (x_mul_a_q),
    .b_i      (x_mul_b_q),
    .y_o      (mul_y)
  );

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      m3_valid_q <= 1'b0;
      m4_valid_q <= 1'b0;
    end else begin
      m3_valid_q <= x0_mul && x_live[0];
      m4_valid_q <= m3_valid_q && !br_kill(br_o, m3_mask_q) && !flush_i;
    end
  end
  always_ff @(posedge clk) begin // no-reset: qualified by the valid bits
    if (x0_mul) begin
      m3_mask_q <= br_clear(br_o, x_mask_q[0]);
      m3_tag_q  <= '{wr: x_uop_q[0].wr, pd: x_uop_q[0].pd, rob: x_uop_q[0].rob};
    end
    if (m3_valid_q) begin
      m4_mask_q <= br_clear(br_o, m3_mask_q);
      m4_tag_q  <= m3_tag_q;
    end
  end

  // ---- port 0: divider ----
  // One divide at a time, tracked from selection until its result is on the
  // bus, so that a kill at any point drops it.
  typedef enum logic [2:0] {D_IDLE, D_WAIT, D_RUN, D_BOOK, D_BUS1, D_BUS2} dstate_t;
  dstate_t   d_state_q;
  br_mask_t  d_mask_q;
  tag_t      d_tag_q;
  logic      div_done, div_kill, div_start, div_sel, div_book, mul_book;

  assign div_sel   = iss_valid_i[0] && (iss_uop_i[0].fu == FU_DIV);
  assign div_kill  = (d_state_q != D_IDLE) && (br_kill(br_o, d_mask_q) || flush_i);
  assign div_start = x0_div && x_live[0];
  // The bus is booked for the next cycle. The multiplier cannot wait, the
  // divider can.
  assign mul_book  = rr_mul && !br_kill(br_o, rr_mask_q[0]) && !flush_i;
  assign div_book  = (d_state_q == D_RUN) && div_done && !mul_book;

  div u_div (
    .clk, .rst_n,
    .start_i  (div_start),
    .kill_i   (div_kill),
    .funct3_i (x_uop_q[0].funct3),
    .a_i      (x_a_q[0]),
    .b_i      (x_b_q[0]),
    .done_o   (div_done),
    .y_o      (div_y)
  );

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      d_state_q <= D_IDLE;
    end else if (div_kill) begin
      d_state_q <= D_IDLE;
    end else begin
      unique case (d_state_q)
        D_IDLE:  if (div_sel)   d_state_q <= D_WAIT;
        D_WAIT:  if (div_start) d_state_q <= D_RUN;
        D_RUN:   if (div_book)  d_state_q <= D_BOOK;
        D_BOOK:  d_state_q <= D_BUS1;
        D_BUS1:  d_state_q <= D_BUS2;
        default: d_state_q <= D_IDLE;
      endcase
    end
  end
  always_ff @(posedge clk) begin // no-reset: qualified by d_state_q
    if (div_sel) begin
      d_mask_q <= iss_mask_i[0];
      d_tag_q  <= '{wr: iss_uop_i[0].wr, pd: iss_uop_i[0].pd, rob: iss_uop_i[0].rob};
    end else if (br_o.valid) begin
      d_mask_q <= br_clear(br_o, d_mask_q);
    end
  end

  // Its own flop, set from the selection on. It drops a cycle after the state
  // is idle again.
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) div_busy_o <= 1'b0;
    else        div_busy_o <= div_sel || (d_state_q != D_IDLE);
  end

  // ---- port 0: result bus ----
  // from registers: this is where the wakeup loop starts
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      late_slot_o <= 1'b0;
      late_wake_o <= '0;
    end else begin
      late_slot_o       <= mul_book || (div_book && !div_kill);
      late_wake_o.valid <= mul_book ? rr_uop_q[0].wr : (div_book && !div_kill && d_tag_q.wr);
      late_wake_o.pd    <= mul_book ? rr_uop_q[0].pd : d_tag_q.pd;
    end
  end

  always_comb begin
    if (m4_valid_q)
      wb[0] = '{valid: 1'b1, wr: m4_tag_q.wr, pd: m4_tag_q.pd, rob: m4_tag_q.rob, data: mul_y};
    else if (d_state_q == D_BUS2)
      wb[0] = '{valid: 1'b1, wr: d_tag_q.wr, pd: d_tag_q.pd, rob: d_tag_q.rob, data: div_y};
    else
      wb[0] = '{valid: x0_alu, wr: x_uop_q[0].wr, pd: x_uop_q[0].pd,
                rob: x_uop_q[0].rob, data: alu0_y};
  end

  // ---- port 1: ALU 1, branches, csr ----
  logic [31:0] link;
  logic        x1_br, x1_csr;
  exc_t        exc_br;

  assign x1_br  = x_live[1] && (x_uop_q[1].fu == FU_BR);
  assign x1_csr = x_valid_q[1] && (x_uop_q[1].fu == FU_CSR);

  alu u_alu1 (.op_i(x_uop_q[1].alu_op), .a_i(x_a_q[1]), .b_i(x_b_q[1]), .y_o(alu1_y));

  // The comparison ends in a register and the whole core hears of it in the
  // next cycle. What issues in between carries the branch's mask bit and is
  // killed then. Until then the branch may not retire: the ROB marks it done
  // from br_o, not from its result.
  br_res_t br_x;
  exc_t    exc_q;
  branch_unit u_branch (
    .valid_i (x1_br),
    .uop_i   (x_uop_q[1]),
    .a_i     (x_a_q[1]),
    .b_i     (x_b_q[1]),
    .res_o   (br_x),
    .link_o  (link),
    .exc_o   (exc_br)
  );
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      br_o  <= '0;
      exc_q <= '0;
    end else begin
      br_o.valid  <= br_x.valid;
      exc_q.valid <= exc_br.valid;
      if (x_valid_q[1] && (x_uop_q[1].fu == FU_BR)) begin  // the rest is read behind valid
        br_o  <= br_x;
        exc_q <= exc_br;
      end
    end
  end
  // an older exception flushing in this cycle overrides both
  always_comb begin
    exc_br_o = exc_q;
    exc_br_o.valid = exc_q.valid && !flush_i;
  end

  assign csr_valid_o    = x1_csr;
  assign csr_funct3_o   = x_uop_q[1].funct3;
  assign csr_imm_o      = x_uop_q[1].imm;
  assign csr_rs1_o      = x_a_q[1];
  assign csr_rs1_zero_o = (x_uop_q[1].ps1 == '0);

  always_comb begin
    // a jump that traps writes nothing: it never commits
    wb[1].valid = x_valid_q[1];
    wb[1].wr    = x_uop_q[1].wr;
    wb[1].pd    = x_uop_q[1].pd;
    wb[1].rob   = x_uop_q[1].rob;
    wb[1].data  = (x_uop_q[1].fu == FU_BR) ? link : (x1_csr ? csr_rdata_i : alu1_y);
  end

  assign wb_o     = wb;
  assign wb1_br_o = (x_uop_q[1].fu == FU_BR);

  // ---- port 2: address unit ----
  assign agu_valid_o = x_live[2];
  assign agu_uop_o   = x_uop_q[2];
  assign agu_mask_o  = br_clear(br_o, x_mask_q[2]);
  assign agu_addr_o  = x_a_q[2] + x_uop_q[2].imm;
  assign agu_base_o  = x_a_q[2];
  assign agu_data_o  = x_b_q[2];

`ifndef SYNTHESIS
  a_one_writer_per_bus : assert property (@(posedge clk) disable iff (!rst_n)
    $onehot0({m4_valid_q, d_state_q == D_BUS2, x0_alu}))
    else $error("execute: two results on port 0's bus");
  a_no_write_x0 : assert property (@(posedge clk) disable iff (!rst_n)
    !(wb[0].valid && wb[0].wr && (wb[0].pd == '0)) &&
    !(wb[1].valid && wb[1].wr && (wb[1].pd == '0)) &&
    !(wb_load_i.valid && wb_load_i.wr && (wb_load_i.pd == '0)))
    else $error("execute: write to physical register 0");
`endif

endmodule : execute
