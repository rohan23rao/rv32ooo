// Integer ALU. Combinational.
module alu
  import ooo_pkg::*;
(
  input  alu_op_t      op_i,
  input  logic [31:0]  a_i,
  input  logic [31:0]  b_i,
  output logic [31:0]  y_o
);

  logic [32:0] sub;
  logic        lt_s, lt_u;
  assign sub  = {1'b0, a_i} - {1'b0, b_i};
  assign lt_u = sub[32];
  assign lt_s = (a_i[31] != b_i[31]) ? a_i[31] : sub[32];

  always_comb begin
    unique case (op_i)
      ALU_ADD:  y_o = a_i + b_i;
      ALU_SUB:  y_o = sub[31:0];
      ALU_SLL:  y_o = a_i << b_i[4:0];
      ALU_SLT:  y_o = {31'd0, lt_s};
      ALU_SLTU: y_o = {31'd0, lt_u};
      ALU_XOR:  y_o = a_i ^ b_i;
      ALU_SRL:  y_o = a_i >> b_i[4:0];
      ALU_SRA:  y_o = $signed(a_i) >>> b_i[4:0];
      ALU_OR:   y_o = a_i | b_i;
      ALU_AND:  y_o = a_i & b_i;
      default:  y_o = '0;
    endcase
  end

endmodule : alu
