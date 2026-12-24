// The compare without a carry chain says the same as adding and comparing.
module sum_eq_fv
  import ooo_pkg::*;
(
  input logic [31:0] a, b, k
);
  always_comb p_same: assert (sum_eq(a, b, k) == ((a + b) == k));
endmodule : sum_eq_fv
