// Physical register file: 6 read ports, 3 write ports, flip-flops.
//
// Reads are combinational and see the array as it was at the clock edge; a
// value being written this cycle comes from the bypass network. Register 0
// is a constant.

module regfile
  import ooo_pkg::*;
(
  input  logic               clk,
  input  preg_t [5:0]        raddr_i,
  output logic [5:0][31:0]   rdata_o,
  input  logic [2:0]         we_i,
  input  preg_t [2:0]        waddr_i,
  input  logic [2:0][31:0]   wdata_i
);

  logic [31:0] mem_q [NPHYS];

  always_ff @(posedge clk) begin // no-reset: a register is written before it is read
    mem_q[0] <= '0;
    for (int unsigned r = 1; r < NPHYS; r++) begin
      for (int w = 0; w < 3; w++)
        if (we_i[w] && (waddr_i[w] == preg_t'(r))) mem_q[r] <= wdata_i[w];
    end
  end

  always_comb begin
    for (int p = 0; p < 6; p++) rdata_o[p] = mem_q[raddr_i[p]];
  end

endmodule : regfile
