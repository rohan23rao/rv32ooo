// Return address stack, used at decode.
//
// push and pop are speculative. Every instruction leaves decode with the
// pointer and the top entry as they were right after it; a mispredict writes
// those two back. An entry deeper than the top that the wrong path overwrote
// is lost: that return mispredicts, nothing worse.

module ras
  import ooo_pkg::*;
(
  input  logic      clk,
  input  logic      rst_n,
  input  logic      push_i,
  input  logic      pop_i,
  input  pc_t       push_pc_i,
  output ras_ptr_t  ptr_o,         // before this cycle's push or pop
  output pc_t       top_o,
  output ras_ptr_t  ptr_after_o,   // after it
  output pc_t       top_after_o,
  input  logic      restore_i,
  input  ras_ptr_t  restore_ptr_i,
  input  pc_t       restore_top_i
);

  pc_t      stack_q [RAS_ENTRIES];
  ras_ptr_t ptr_q;

  assign ptr_o = ptr_q;
  assign top_o = stack_q[ptr_q];

  always_comb begin
    ptr_after_o = ptr_q;
    top_after_o = top_o;
    if (push_i) begin
      ptr_after_o = ptr_q + ras_ptr_t'(1);
      top_after_o = push_pc_i;
    end else if (pop_i) begin
      ptr_after_o = ptr_q - ras_ptr_t'(1);
      top_after_o = stack_q[ptr_after_o];
    end
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n)         ptr_q <= '0;
    else if (restore_i) ptr_q <= restore_ptr_i;
    else                ptr_q <= ptr_after_o;
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      for (int i = 0; i < RAS_ENTRIES; i++) stack_q[i] <= RESET_PC[31:2];
    end else if (restore_i) begin
      stack_q[restore_ptr_i] <= restore_top_i;
    end else if (push_i) begin
      stack_q[ptr_after_o] <= push_pc_i;
    end
  end

endmodule : ras
