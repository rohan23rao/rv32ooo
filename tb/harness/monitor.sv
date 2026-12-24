// Watches the core from outside.
//
//   - hands every retiring instruction and every trap to the checker, which
//     steps the reference model
//   - checks every cycle that each physical register is in exactly one place
//   - checks that nothing killed has an effect after the kill
//   - checks that an instruction issues once, with its operands there

module monitor
  import ooo_pkg::*;
(
  input logic clk,
  input logic rst_n
);

  import "DPI-C" context function void dut_commit(
    input int pc, input int insn, input bit wr, input int rd, input int data,
    input bit is_ld, input bit is_st, input int maddr, input int mdata, input int cycle);
  import "DPI-C" context function void dut_trap(
    input int pc, input int cause, input int tval, input int cycle);

`define CORE ooo_tb.dut.u_core
`define ROB  ooo_tb.dut.u_core.u_rob
`define FL   ooo_tb.dut.u_core.u_rename.u_free_list
`define MAP  ooo_tb.dut.u_core.u_rename.u_map
`define EXEC ooo_tb.dut.u_core.u_exec

  int cycle_q;
  always_ff @(posedge clk) cycle_q <= rst_n ? cycle_q + 1 : 0;

  // ---- shadow of the reorder buffer: what the RTL does not keep ----
  logic [31:0]            insn_q  [ROB_ENTRIES];
  logic [31:0]            maddr_q [ROB_ENTRIES];
  logic [31:0]            mdata_q [ROB_ENTRIES];
  logic [ROB_ENTRIES-1:0] issued_q;

  always_ff @(posedge clk) begin
    for (int s = 0; s < 2; s++) begin
      if (`CORE.disp_valid[s]) begin
        insn_q[`CORE.disp_uop[s].rob]   <= `CORE.dec_uop[s].insn;
        issued_q[`CORE.disp_uop[s].rob] <= 1'b0;
      end
    end
    for (int p = 0; p < 3; p++)
      if (`CORE.iss_valid[p]) issued_q[`CORE.iss_uop[p].rob] <= 1'b1;
    if (`CORE.agu_valid) begin
      maddr_q[`CORE.agu_uop.rob] <= `CORE.agu_addr;
      mdata_q[`CORE.agu_uop.rob] <= `CORE.agu_data;
    end
  end

  // ---- retirement ----
  // The value is read from the physical register file, not from a bus: it
  // has to be where the committed map says it is.
  rob_idx_t ri [2];
  assign ri[0] = `ROB.head_q;
  assign ri[1] = `ROB.head_q + rob_idx_t'(1);

  always @(posedge clk) begin
    if (rst_n) begin
      for (int s = 0; s < 2; s++) begin
        if (`CORE.commit[s].valid)
          dut_commit({`ROB.ent_q[ri[s]].pc, 2'b00}, insn_q[ri[s]],
                     `CORE.commit[s].wr, int'(`CORE.commit[s].rd),
                     `EXEC.u_rf.mem_q[`CORE.commit[s].pd],
                     `CORE.commit[s].is_ld, `CORE.commit[s].is_st,
                     maddr_q[ri[s]], mdata_q[ri[s]], cycle_q);
      end
      if (`CORE.trap)
        dut_trap({`CORE.trap_pc, 2'b00}, int'(`CORE.trap_cause), `CORE.trap_tval, cycle_q);
    end
  end

  // ---- every physical register is in exactly one place ----
  // The committed map, the destination of an instruction in flight, or the
  // free list. An old mapping waiting in the reorder buffer is one of the
  // first two, seen from the instruction that replaces it.
  localparam int unsigned FL_DEPTH = NPHYS - 32;

  always @(posedge clk) begin : conservation
    automatic int seen [NPHYS];
    automatic int n_free;
    automatic bit old_ok;
    if (rst_n) begin
      for (int r = 0; r < NPHYS; r++) seen[r] = 0;
      seen[0] = 1;
      for (int a = 1; a < 32; a++) seen[`MAP.commit_q[a]]++;
      for (int i = 0; i < int'(`ROB.cnt_q); i++) begin
        automatic rob_idx_t e = `ROB.head_q + rob_idx_t'(i);
        if (`ROB.ent_q[e].wr) begin
          seen[`ROB.ent_q[e].pd]++;
          // the old mapping: in the committed map, or an older destination
          old_ok = (`MAP.commit_q[`ROB.ent_q[e].rd] == `ROB.ent_q[e].pd_old);
          for (int j = 0; j < i; j++) begin
            automatic rob_idx_t o = `ROB.head_q + rob_idx_t'(j);
            if (`ROB.ent_q[o].wr && (`ROB.ent_q[o].pd == `ROB.ent_q[e].pd_old)
                && (`ROB.ent_q[o].rd == `ROB.ent_q[e].rd)) old_ok = 1'b1;
          end
          a_old_mapping : assert (old_ok)
            else $error("monitor: rob %0d frees a register it does not own", e);
        end
      end
      n_free = int'(`FL.free_cnt_o);
      for (int i = 0; i < n_free; i++)
        seen[`FL.mem_q[(int'(`FL.head_q) + i) % FL_DEPTH]]++;
      for (int r = 0; r < NPHYS; r++)
        a_one_place : assert (seen[r] == 1)
          else $error("monitor: physical register %0d is in %0d places", r, seen[r]);
      a_x0_zero : assert (`EXEC.u_rf.mem_q[0] == '0 || cycle_q < 2)
        else $error("monitor: x0 is not zero");
    end
  end

  // ---- nothing killed has an effect ----
  function automatic bit live(rob_idx_t r);
    return int'(rob_idx_t'(r - `ROB.head_q)) < int'(`ROB.cnt_q);
  endfunction

  always @(posedge clk) begin : effects
    if (rst_n) begin
      for (int w = 0; w < 3; w++) begin
        automatic wb_t b = (w == 2) ? `CORE.wb_load : `CORE.wb_x[w[0]];
        if (b.valid)
          a_write_is_live : assert (live(b.rob) && !`ROB.done_q[b.rob]
                                    && (!b.wr || `ROB.ent_q[b.rob].pd == b.pd))
            else $error("monitor: bus %0d writes for a dead instruction", w);
      end
      if (`CORE.st_done)
        a_store_is_live : assert (live(`CORE.st_rob) && `ROB.ent_q[`CORE.st_rob].is_st)
          else $error("monitor: a dead store reported its address");
      if (`CORE.exc_br.valid)
        a_exc_br_live : assert (live(`CORE.exc_br.rob))
          else $error("monitor: a dead branch raised an exception");
      if (`CORE.exc_mem.valid)
        a_exc_mem_live : assert (live(`CORE.exc_mem.rob))
          else $error("monitor: a dead access raised an exception");
      if (`CORE.load_wake.valid)
        a_load_wake_live : assert (live(ooo_tb.dut.u_core.u_lsu.m1_rob_q))
          else $error("monitor: a dead load woke a consumer");
      if (`CORE.late_wake.valid && `CORE.late_slot)
        a_late_wake_busy : assert (wr_pending[`CORE.late_wake.pd])
          else $error("monitor: a dead multiply or divide woke a consumer");
      for (int p = 0; p < 3; p++) begin
        if (`CORE.iss_valid[p])
          a_issue_once : assert (live(`CORE.iss_uop[p].rob) && !issued_q[`CORE.iss_uop[p].rob])
            else $error("monitor: port %0d issued rob %0d twice or dead", p, `CORE.iss_uop[p].rob);
      end
    end
  end

  // ---- operands are there when they are read ----
  logic [NPHYS-1:0] wr_pending;      // allocated, value not written yet
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      wr_pending <= '0;
    end else begin
      for (int w = 0; w < 2; w++)
        if (`CORE.wb_x[w].valid && `CORE.wb_x[w].wr) wr_pending[`CORE.wb_x[w].pd] <= 1'b0;
      if (`CORE.wb_load.valid && `CORE.wb_load.wr) wr_pending[`CORE.wb_load.pd] <= 1'b0;
      for (int s = 0; s < 2; s++)
        if (`CORE.disp_valid[s] && `CORE.disp_uop[s].wr) wr_pending[`CORE.disp_uop[s].pd] <= 1'b1;
      // the register file is what counts after a full flush
      if (`CORE.flush) wr_pending <= '0;
    end
  end

  function automatic bit there(preg_t p);
    bit byp;
    byp = 1'b0;
    for (int w = 0; w < 2; w++)
      byp |= `CORE.wb_x[w].valid && `CORE.wb_x[w].wr && (`CORE.wb_x[w].pd == p);
    return (p == '0) || !wr_pending[p] || byp;
  endfunction

  always @(posedge clk) begin : operands
    if (rst_n) begin
      for (int p = 0; p < 3; p++) begin
        if (`EXEC.x_valid_q[p] || 1'b0) ;
        if (`EXEC.rr_valid_q[p] && live(`EXEC.rr_uop_q[p].rob))
          a_operands_there : assert (there(`EXEC.rr_uop_q[p].ps1) && there(`EXEC.rr_uop_q[p].ps2))
            else $error("monitor: port %0d read an operand that is not there", p);
      end
    end
  end

endmodule : monitor
