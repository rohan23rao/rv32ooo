// Pipelined multiplier, three stages, one result per cycle.
//
//   X1  four partial products of 17 x 17 bits or less
//   X2  add them
//   X3  pick the half (the result leaves combinationally)
//
// Only data moves here. Which cycles hold a live result is tracked with the
// tags, outside.

module mul (
  input  logic         clk,
  input  logic         en1_i,        // stage X1 holds a multiply
  input  logic         en2_i,
  input  logic [2:0]   funct3_i,
  input  logic [31:0]  a_i,
  input  logic [31:0]  b_i,
  output logic [31:0]  y_o
);

  logic               a_sgn, b_sgn;
  logic signed [16:0] ah, bh;
  logic signed [16:0] al, bl;

  // mul: low half, sign does not matter. mulh: s x s, mulhsu: s x u, mulhu
  assign a_sgn = a_i[31] && (funct3_i[1:0] != 2'b11);
  assign b_sgn = b_i[31] && (funct3_i[1:0] == 2'b01);
  assign ah = {a_sgn, a_i[31:16]};
  assign bh = {b_sgn, b_i[31:16]};
  assign al = {1'b0, a_i[15:0]};
  assign bl = {1'b0, b_i[15:0]};

  logic signed [33:0] hh_q, hl_q, lh_q, ll_q;
  logic signed [63:0] sum_q;
  logic               low1_q, low2_q;

  always_ff @(posedge clk) begin // no-reset: qualified by the tag pipeline
    if (en1_i) begin
      hh_q   <= ah * bh;
      hl_q   <= ah * bl;
      lh_q   <= al * bh;
      ll_q   <= al * bl;
      low1_q <= (funct3_i[1:0] == 2'b00);
    end
    if (en2_i) begin
      sum_q  <= (64'(hh_q) <<< 32) + (64'(hl_q) <<< 16) + (64'(lh_q) <<< 16) + 64'(ll_q);
      low2_q <= low1_q;
    end
  end

  assign y_o = low2_q ? sum_q[31:0] : sum_q[63:32];

endmodule : mul
