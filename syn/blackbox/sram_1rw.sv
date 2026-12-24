// Synthesis stand-in for rtl/lib/sram_1rw.sv: same name, parameters and
// ports, no body, so every array stays a black box in the netlist.
//
// Array area and access time belong to a memory compiler. The timing used for
// the black box is an assumption, see blackbox_lib.py.
//
// Not read by the simulation flow, which uses rtl/lib/sram_1rw.sv.

module sram_1rw #(
  parameter  int unsigned WIDTH = 32,
  parameter  int unsigned DEPTH = 64,
  localparam int unsigned ADDR_BITS = (DEPTH > 1) ? $clog2(DEPTH) : 1
) (
  input  logic                    clk,
  input  logic                    en_i,
  input  logic                    we_i,
  input  logic [ADDR_BITS-1:0]    addr_i,
  input  logic [WIDTH-1:0]        wdata_i,
  input  logic [WIDTH/8-1:0]      wmask_i,
  output logic [WIDTH-1:0]        rdata_o
);
  // empty: black box
endmodule : sram_1rw
