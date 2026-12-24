// Machine-mode CSRs and performance counters.
//
// A csr instruction reads at execution and its write is held until it
// commits. It runs alone in the machine, so nothing between the two can see
// or change the value.

module csr
  import ooo_pkg::*;
(
  input  logic          clk,
  input  logic          rst_n,

  // execute
  input  logic          ex_valid_i,
  input  logic [2:0]    ex_funct3_i,
  input  logic [31:0]   ex_imm_i,       // {zimm, address}
  input  logic [31:0]   ex_rs1_i,
  input  logic          ex_rs1_zero_i,  // rs1 is x0: no write for set and clear
  output logic [31:0]   ex_rdata_o,

  // commit
  input  commit_t [1:0] commit_i,
  input  logic          trap_i,
  input  exc_cause_t    trap_cause_i,
  input  logic [31:0]   trap_tval_i,
  input  pc_t           trap_pc_i,
  input  logic          mret_i,
  output pc_t           trap_vec_o,
  output pc_t           mepc_o,

  // events
  input  logic          ev_mispredict_i,
  input  logic          ev_dmiss_i,
  input  logic          ev_imiss_i
);

  logic        mie_q, mpie_q;
  pc_t         mtvec_q, mepc_q;
  logic [31:0] mtval_q;
  logic        mcause_int_q;
  logic [4:0]  mcause_q;
  logic [63:0] mcycle_q, minstret_q;
  logic [31:0] hpm_q [3];

  logic [11:0] addr;
  logic [31:0] operand, wdata, rdata;
  logic        we;

  assign addr    = ex_imm_i[11:0];
  assign operand = ex_funct3_i[2] ? {27'd0, ex_imm_i[16:12]} : ex_rs1_i;

  always_comb begin
    unique case (addr)
      // MPP reads as machine mode, the only one there is
      CSR_MSTATUS:   rdata = {19'd0, 2'b11, 3'd0, mpie_q, 3'd0, mie_q, 3'd0};
      CSR_MTVEC:     rdata = {mtvec_q, 2'b00};
      CSR_MEPC:      rdata = {mepc_q, 2'b00};
      CSR_MCAUSE:    rdata = {mcause_int_q, 26'd0, mcause_q};
      CSR_MTVAL:     rdata = mtval_q;
      CSR_MCYCLE:    rdata = mcycle_q[31:0];
      CSR_MCYCLEH:   rdata = mcycle_q[63:32];
      CSR_MINSTRET:  rdata = minstret_q[31:0];
      CSR_MINSTRETH: rdata = minstret_q[63:32];
      CSR_MHPM3:     rdata = hpm_q[0];
      CSR_MHPM4:     rdata = hpm_q[1];
      CSR_MHPM5:     rdata = hpm_q[2];
      default:       rdata = '0;
    endcase
  end
  assign ex_rdata_o = rdata;

  always_comb begin
    unique case (ex_funct3_i[1:0])
      2'b10:   wdata = rdata | operand;
      2'b11:   wdata = rdata & ~operand;
      default: wdata = operand;
    endcase
    we = (ex_funct3_i[1:0] == 2'b01) ||
         (ex_funct3_i[2] ? (ex_imm_i[16:12] != 5'd0) : !ex_rs1_zero_i);
  end

  // ---- held until commit ----
  logic        pend_q;
  logic [11:0] pend_addr_q;
  logic [31:0] pend_data_q;
  logic        apply;

  // it is the only instruction in the machine, so the next commit is its own
  assign apply = pend_q && commit_i[0].valid;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      pend_q      <= 1'b0;
      pend_addr_q <= '0;
      pend_data_q <= '0;
    end else if (ex_valid_i) begin
      pend_q      <= we;
      pend_addr_q <= addr;
      pend_data_q <= wdata;
    end else if (apply) begin
      pend_q <= 1'b0;
    end
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      mie_q        <= 1'b0;
      mpie_q       <= 1'b0;
      mtvec_q      <= '0;
      mepc_q       <= '0;
      mtval_q      <= '0;
      mcause_int_q <= 1'b0;
      mcause_q     <= '0;
    end else if (trap_i) begin
      mepc_q       <= trap_pc_i;
      mcause_int_q <= 1'b0;
      mcause_q     <= {1'b0, trap_cause_i};
      mtval_q      <= trap_tval_i;
      mpie_q       <= mie_q;
      mie_q        <= 1'b0;
    end else if (mret_i) begin
      mie_q  <= mpie_q;
      mpie_q <= 1'b1;
    end else if (apply) begin
      unique case (pend_addr_q)
        CSR_MSTATUS: begin mie_q <= pend_data_q[3]; mpie_q <= pend_data_q[7]; end
        CSR_MTVEC:   mtvec_q <= pend_data_q[31:2];
        CSR_MEPC:    mepc_q  <= pend_data_q[31:2];
        CSR_MCAUSE:  begin mcause_int_q <= pend_data_q[31]; mcause_q <= pend_data_q[4:0]; end
        CSR_MTVAL:   mtval_q <= pend_data_q;
        default:     ;
      endcase
    end
  end

  // Counted one cycle late, which nothing can see: a csr instruction runs
  // alone, after everything before it has retired.
  logic [1:0] n_ret_q;
  logic [2:0] ev_q;
  logic       apply_ret, cyc_c_q, ret_c_q;
  assign apply_ret = apply && ((pend_addr_q == CSR_MINSTRET) || (pend_addr_q == CSR_MINSTRETH));
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) n_ret_q <= '0;
    // a write replaces the count of the instruction that does it
    else        n_ret_q <= apply_ret ? 2'd0 : {1'b0, commit_i[0].valid} + {1'b0, commit_i[1].valid};
  end

  // counter written in this cycle, in the order of the reads above
  logic [6:0]  wr_cnt;
  logic [32:0] ret_sum;
  always_comb begin
    wr_cnt[0] = apply && (pend_addr_q == CSR_MCYCLE);
    wr_cnt[1] = apply && (pend_addr_q == CSR_MCYCLEH);
    wr_cnt[2] = apply && (pend_addr_q == CSR_MINSTRET);
    wr_cnt[3] = apply && (pend_addr_q == CSR_MINSTRETH);
    wr_cnt[4] = apply && (pend_addr_q == CSR_MHPM3);
    wr_cnt[5] = apply && (pend_addr_q == CSR_MHPM4);
    wr_cnt[6] = apply && (pend_addr_q == CSR_MHPM5);
  end
  assign ret_sum = {1'b0, minstret_q[31:0]} + 33'(n_ret_q);

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      mcycle_q   <= '0;
      cyc_c_q    <= 1'b0;
      ev_q       <= '0;
      ret_c_q    <= 1'b0;
      minstret_q <= '0;
      for (int i = 0; i < 3; i++) hpm_q[i] <= '0;
    end else begin
      // The upper half gets the carry a cycle late. minstret is still when it
      // is read. mcycle has to be read upper, lower, upper on RV32 anyway.
      // Whatever does not count in this cycle is not clocked.
      {cyc_c_q, mcycle_q[31:0]} <= wr_cnt[0] ? {1'b0, pend_data_q}
                                             : {1'b0, mcycle_q[31:0]} + 33'd1;
      if (cyc_c_q || wr_cnt[1])
        mcycle_q[63:32] <= wr_cnt[1] ? pend_data_q : mcycle_q[63:32] + 32'd1;
      ret_c_q <= !wr_cnt[2] && ret_sum[32];
      if ((n_ret_q != 2'd0) || wr_cnt[2])
        minstret_q[31:0] <= wr_cnt[2] ? pend_data_q : ret_sum[31:0];
      if (ret_c_q || wr_cnt[3])
        minstret_q[63:32] <= wr_cnt[3] ? pend_data_q : minstret_q[63:32] + 32'd1;
      ev_q <= {ev_imiss_i, ev_dmiss_i, ev_mispredict_i};
      for (int i = 0; i < 3; i++)
        if (ev_q[i] || wr_cnt[4+i]) hpm_q[i] <= wr_cnt[4+i] ? pend_data_q : hpm_q[i] + 32'd1;
    end
  end

  assign trap_vec_o = mtvec_q;
  assign mepc_o     = mepc_q;

endmodule : csr
