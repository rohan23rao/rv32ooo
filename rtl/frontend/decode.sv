// Decodes one instruction. Combinational.
//
// The direct target of a jump or branch is computed here, so the front end
// can correct a wrong BTB target without waiting for execution. jal needs no
// checkpoint for that reason: after decode its target is always right, and
// what is left of it is "rd = pc + 4", an ALU operation.
//
// The predictor and return stack fields of the uop are filled in by the
// caller.

module decode
  import ooo_pkg::*;
(
  input  fb_entry_t  ent_i,
  output uop_t       uop_o,
  output logic       is_jal_o,
  output logic       is_cond_o,
  output logic       is_call_o,     // pushes the return stack
  output logic       is_ret_o,      // pops it
  output pc_t        direct_tgt_o   // pc + imm for jal and branches
);

  logic [31:0] insn, pc;
  logic [6:0]  opcode;
  logic [2:0]  f3;
  logic [6:0]  f7;
  logic [31:0] imm_i, imm_s, imm_b, imm_u, imm_j;
  logic [31:0] direct;
  logic        link_rd, link_rs1;

  assign insn   = ent_i.insn;
  assign pc     = {ent_i.pc, 2'b00};
  assign opcode = insn[6:0];
  assign f3     = insn[14:12];
  assign f7     = insn[31:25];

  assign imm_i = {{20{insn[31]}}, insn[31:20]};
  assign imm_s = {{20{insn[31]}}, insn[31:25], insn[11:7]};
  assign imm_b = {{19{insn[31]}}, insn[31], insn[7], insn[30:25], insn[11:8], 1'b0};
  assign imm_u = {insn[31:12], 12'd0};
  assign imm_j = {{11{insn[31]}}, insn[31], insn[19:12], insn[20], insn[30:21], 1'b0};

  assign direct       = pc + (is_jal_o ? imm_j : imm_b);
  assign direct_tgt_o = direct[31:2];

  // x1 and x5 are the link registers of the calling convention
  assign link_rd  = (insn[11:7] == 5'd1) || (insn[11:7] == 5'd5);
  assign link_rs1 = (insn[19:15] == 5'd1) || (insn[19:15] == 5'd5);

  assign is_jal_o  = (opcode == 7'b1101111);
  assign is_cond_o = uop_o.is_br && !uop_o.is_jalr;
  assign is_call_o = (is_jal_o || uop_o.is_jalr) && link_rd;
  assign is_ret_o  = uop_o.is_jalr && link_rs1 && !link_rd;

  logic illegal;
  logic use_rs1, use_rs2, use_rd;

  always_comb begin
    uop_o            = '0;
    uop_o.pc         = ent_i.pc;
    uop_o.insn       = insn;
    uop_o.fu         = FU_ALU;
    uop_o.alu_op     = ALU_ADD;
    uop_o.funct3     = f3;
    uop_o.imm        = imm_i;
    uop_o.pred_taken = ent_i.pred_taken;
    uop_o.pred_tgt   = ent_i.pred_tgt;
    uop_o.ghr        = ent_i.ghr;
    uop_o.pht_idx    = ent_i.pht_idx;
    illegal = 1'b0;
    use_rs1 = 1'b0;
    use_rs2 = 1'b0;
    use_rd  = 1'b0;

    unique case (opcode)
      7'b0110111: begin  // lui: x0 + imm
        use_rd = 1'b1; uop_o.op2_imm = 1'b1; uop_o.imm = imm_u;
      end
      7'b0010111: begin  // auipc
        use_rd = 1'b1; uop_o.op1_pc = 1'b1; uop_o.op2_imm = 1'b1; uop_o.imm = imm_u;
      end
      7'b1101111: begin  // jal: rd = pc + 4
        use_rd = 1'b1; uop_o.op1_pc = 1'b1; uop_o.op2_imm = 1'b1; uop_o.imm = 32'd4;
        if (direct[1]) begin
          uop_o.exc   = 1'b1;
          uop_o.cause = EXC_IADDR_MISALIGNED;
          uop_o.tval  = direct;
        end
      end
      7'b1100111: begin  // jalr
        use_rd = 1'b1; use_rs1 = 1'b1;
        uop_o.fu = FU_BR; uop_o.is_br = 1'b1; uop_o.is_jalr = 1'b1;
        illegal = (f3 != 3'b000);
      end
      7'b1100011: begin  // conditional branch
        use_rs1 = 1'b1; use_rs2 = 1'b1;
        uop_o.fu = FU_BR; uop_o.is_br = 1'b1; uop_o.imm = imm_b;
        illegal = (f3[2:1] == 2'b01);
      end
      7'b0000011: begin  // load
        use_rd = 1'b1; use_rs1 = 1'b1; uop_o.fu = FU_LD;
        illegal = (f3 == 3'b011) || (f3[2:1] == 2'b11);
      end
      7'b0100011: begin  // store
        use_rs1 = 1'b1; use_rs2 = 1'b1; uop_o.fu = FU_ST; uop_o.imm = imm_s;
        illegal = f3[2] || (f3 == 3'b011);
      end
      7'b0010011: begin  // register-immediate
        use_rd = 1'b1; use_rs1 = 1'b1; uop_o.op2_imm = 1'b1;
        unique case (f3)
          3'b000: uop_o.alu_op = ALU_ADD;
          3'b010: uop_o.alu_op = ALU_SLT;
          3'b011: uop_o.alu_op = ALU_SLTU;
          3'b100: uop_o.alu_op = ALU_XOR;
          3'b110: uop_o.alu_op = ALU_OR;
          3'b111: uop_o.alu_op = ALU_AND;
          3'b001: begin
            uop_o.alu_op = ALU_SLL;
            illegal = (f7 != 7'd0);
          end
          default: begin
            uop_o.alu_op = f7[5] ? ALU_SRA : ALU_SRL;
            illegal = ((f7 & 7'b1011111) != 7'd0);
          end
        endcase
      end
      7'b0110011: begin  // register-register
        use_rd = 1'b1; use_rs1 = 1'b1; use_rs2 = 1'b1;
        if (f7 == 7'b0000001) begin
          uop_o.fu = f3[2] ? FU_DIV : FU_MUL;
        end else begin
          unique case (f3)
            3'b000:  uop_o.alu_op = f7[5] ? ALU_SUB : ALU_ADD;
            3'b001:  uop_o.alu_op = ALU_SLL;
            3'b010:  uop_o.alu_op = ALU_SLT;
            3'b011:  uop_o.alu_op = ALU_SLTU;
            3'b100:  uop_o.alu_op = ALU_XOR;
            3'b101:  uop_o.alu_op = f7[5] ? ALU_SRA : ALU_SRL;
            3'b110:  uop_o.alu_op = ALU_OR;
            default: uop_o.alu_op = ALU_AND;
          endcase
          illegal = (f7 != 7'd0) &&
                    !((f7 == 7'b0100000) && ((f3 == 3'b000) || (f3 == 3'b101)));
        end
      end
      7'b0001111: begin  // fence: one core, stores drain in order, nothing to do
        uop_o.fu = FU_NONE;
        illegal = (f3 != 3'b000);
      end
      7'b1110011: begin  // system
        if (f3 == 3'b000) begin
          uop_o.fu = FU_NONE;
          unique case (insn)
            32'h0000_0073: begin uop_o.exc = 1'b1; uop_o.cause = EXC_ECALL_M; end
            32'h0010_0073: begin
              uop_o.exc = 1'b1; uop_o.cause = EXC_BREAKPOINT; uop_o.tval = pc;
            end
            32'h3020_0073: begin uop_o.is_mret = 1'b1; uop_o.is_sys = 1'b1; end
            default:       illegal = 1'b1;
          endcase
        end else begin
          // csr: address in imm[11:0], immediate operand in imm[16:12]
          use_rd = 1'b1; use_rs1 = !f3[2];
          uop_o.fu = FU_CSR; uop_o.is_sys = 1'b1;
          uop_o.imm = {15'd0, insn[19:15], insn[31:20]};
          illegal = (f3 == 3'b100) || !csr_exists(insn[31:20]);
        end
      end
      default: illegal = 1'b1;
    endcase

    if (illegal) begin
      uop_o.exc     = 1'b1;
      uop_o.cause   = EXC_ILLEGAL;
      uop_o.tval    = insn;
      uop_o.is_sys  = 1'b0;
      uop_o.is_mret = 1'b0;
    end
    // an instruction that traps does nothing else
    if (uop_o.exc) begin
      uop_o.fu      = FU_NONE;
      uop_o.is_br   = 1'b0;
      uop_o.is_jalr = 1'b0;
      use_rs1 = 1'b0;
      use_rs2 = 1'b0;
      use_rd  = 1'b0;
    end

    uop_o.rs1 = use_rs1 ? insn[19:15] : 5'd0;
    uop_o.rs2 = use_rs2 ? insn[24:20] : 5'd0;
    uop_o.rd  = insn[11:7];
    uop_o.wr  = use_rd && (insn[11:7] != 5'd0);
  end

endmodule : decode
