// Resolves conditional branches and jalr. Combinational.
//
// Decode has already checked the target of a taken conditional branch, so
// only its direction can be wrong here. For jalr the target is compared.
// A taken jump to an address that is not a multiple of four raises an
// exception instead of redirecting.

module branch_unit
  import ooo_pkg::*;
(
  input  logic         valid_i,
  input  iq_uop_t      uop_i,
  input  logic [31:0]  a_i,
  input  logic [31:0]  b_i,
  output br_res_t      res_o,
  output logic [31:0]  link_o,
  output exc_t         exc_o
);

  logic        eq, lt_u, lt_s, cond, taken, wrong, misaligned;
  logic [32:0] sub;
  logic [31:0] pc, base, tgt_sum, tgt;
  pc_t         seq;

  assign sub  = {1'b0, a_i} - {1'b0, b_i};
  assign eq   = (a_i == b_i);
  assign lt_u = sub[32];
  assign lt_s = (a_i[31] != b_i[31]) ? a_i[31] : sub[32];

  always_comb begin
    unique case (uop_i.funct3[2:1])
      2'b00:   cond = eq;
      2'b10:   cond = lt_s;
      2'b11:   cond = lt_u;
      default: cond = 1'b0;
    endcase
    if (uop_i.funct3[0]) cond = !cond;
  end

  assign pc      = {uop_i.pc, 2'b00};
  assign base    = uop_i.is_jalr ? a_i : pc;
  assign tgt_sum = base + uop_i.imm;
  assign tgt     = {tgt_sum[31:1], tgt_sum[0] && !uop_i.is_jalr};
  assign seq     = uop_i.pc + pc_t'(1);
  assign link_o  = {seq, 2'b00};

  assign taken      = uop_i.is_jalr || cond;
  assign misaligned = taken && tgt[1];
  assign wrong      = uop_i.is_jalr
                    ? (!uop_i.pred_taken || (uop_i.pred_tgt != tgt[31:2]))
                    : (cond != uop_i.pred_taken);

  always_comb begin
    res_o.valid      = valid_i;
    res_o.mispredict = wrong && !misaligned;
    res_o.ckpt       = uop_i.ckpt;
    res_o.rob        = uop_i.rob;
    res_o.target     = taken ? tgt[31:2] : seq;
    res_o.is_jalr    = uop_i.is_jalr;
    res_o.taken      = taken && !misaligned;
    res_o.pc         = uop_i.pc;
    res_o.br_tgt     = tgt[31:2];

    exc_o.valid = valid_i && misaligned;
    exc_o.rob   = uop_i.rob;
    exc_o.cause = EXC_IADDR_MISALIGNED;
    exc_o.tval  = tgt;
  end

endmodule : branch_unit
