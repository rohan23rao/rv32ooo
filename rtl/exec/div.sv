// Iterative divider: restoring, one quotient bit per cycle on magnitudes.
//
// 32 cycles of iteration, then the result is held until the next start.
// Division by zero needs no special case for the remainder; the quotient
// comes out all ones as long as it is not negated. The overflow case
// -2^31 / -1 works out by itself.
//
// kill_i drops the operation. The next start can come in the next cycle.

module div (
  input  logic         clk,
  input  logic         rst_n,
  input  logic         start_i,
  input  logic         kill_i,
  input  logic [2:0]   funct3_i,     // 100 div, 101 divu, 110 rem, 111 remu
  input  logic [31:0]  a_i,
  input  logic [31:0]  b_i,
  output logic         done_o,       // result valid, held
  output logic [31:0]  y_o
);

  logic        run_q, done_q;
  logic [4:0]  cnt_q;
  logic [31:0] quo_q, rem_q, dvs_q;
  logic        neg_quo_q, neg_rem_q, is_rem_q;

  logic        sgn, a_neg, b_neg;
  assign sgn   = !funct3_i[0];
  assign a_neg = sgn && a_i[31];
  assign b_neg = sgn && b_i[31];

  // shift the next dividend bit in, try the subtraction
  logic [32:0] shifted, diff;
  assign shifted = {rem_q, quo_q[31]};
  assign diff    = shifted - {1'b0, dvs_q};

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      run_q  <= 1'b0;
      done_q <= 1'b0;
      cnt_q  <= '0;
    end else if (kill_i) begin
      run_q  <= 1'b0;
      done_q <= 1'b0;
    end else if (start_i) begin
      run_q  <= 1'b1;
      done_q <= 1'b0;
      cnt_q  <= 5'd31;
    end else if (run_q) begin
      cnt_q  <= cnt_q - 5'd1;
      run_q  <= (cnt_q != 5'd0);
      done_q <= (cnt_q == 5'd0);
    end
  end

  always_ff @(posedge clk) begin // no-reset: loaded by start_i
    if (start_i) begin
      quo_q     <= a_neg ? -a_i : a_i;
      dvs_q     <= b_neg ? -b_i : b_i;
      neg_quo_q <= (a_neg != b_neg) && (b_i != '0);
      neg_rem_q <= a_neg;
      is_rem_q  <= funct3_i[1];
    end else if (run_q) begin
      quo_q <= {quo_q[30:0], !diff[32]};
    end
    // Cleared by masking, not by `if (start_i) rem_q <= '0`: that would become a
    // synchronous reset, which has no clock gate. The clock would then reach
    // rem_q earlier than quo_q, and the loop between them pays for it.
    if (start_i || run_q)
      rem_q <= (diff[32] ? shifted[31:0] : diff[31:0]) & {32{!start_i}};
  end

  logic [31:0] mag;
  assign mag    = is_rem_q ? rem_q : quo_q;
  assign y_o    = (is_rem_q ? neg_rem_q : neg_quo_q) ? -mag : mag;
  assign done_o = done_q;

endmodule : div
