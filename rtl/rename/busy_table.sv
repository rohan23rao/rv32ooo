// One bit per physical register: set when it is allocated, cleared when the
// instruction that writes it wakes its consumers. Read at dispatch to decide
// whether a source starts out ready.

module busy_table
  import ooo_pkg::*;
(
  input  logic              clk,
  input  logic              rst_n,
  input  logic [1:0]        set_i,
  input  logic              first_i,        // slot 0 writes set_preg_i[0]
  input  preg_t [1:0]       set_preg_i,
  input  wake_t [2:0]       wake_i,
  input  preg_t [1:0]       ps1_i,
  input  preg_t [1:0]       ps2_i,
  output logic [1:0]        rdy1_o,
  output logic [1:0]        rdy2_o
);

  logic [NPHYS-1:0] busy_q, busy_now;

  // a wakeup in the cycle of the read counts
  always_comb begin
    busy_now = busy_q;
    for (int w = 0; w < 3; w++)
      if (wake_i[w].valid) busy_now[wake_i[w].pd] = 1'b0;
  end

  // Slot 1 may read the register slot 0 is allocating this cycle. That one
  // is not in the table yet.
  always_comb begin
    for (int s = 0; s < 2; s++) begin
      rdy1_o[s] = !busy_now[ps1_i[s]];
      rdy2_o[s] = !busy_now[ps2_i[s]];
    end
    if (first_i && (ps1_i[1] == set_preg_i[0])) rdy1_o[1] = 1'b0;
    if (first_i && (ps2_i[1] == set_preg_i[0])) rdy2_o[1] = 1'b0;
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      busy_q <= '0;
    end else begin
      busy_q <= busy_now;
      for (int s = 0; s < 2; s++)
        if (set_i[s]) busy_q[set_preg_i[s]] <= 1'b1;
    end
  end

endmodule : busy_table
