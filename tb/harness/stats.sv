// Where the cycles go. Two views, each putting every cycle in one bucket.
//
//   dispatch  why the pair of slots at rename was not fully used
//   commit    what the oldest instruction is waiting for

module stats
  import ooo_pkg::*;
(
  input logic clk,
  input logic rst_n,
  input logic clear_i,
  input logic dump_i
);

  import "DPI-C" context function void dut_stat(input string name, input longint value);

`define CORE ooo_tb.dut.u_core
`define REN  ooo_tb.dut.u_core.u_rename
`define ROB  ooo_tb.dut.u_core.u_rob

  // class of every instruction in flight, for the commit view
  fu_t fu_q [ROB_ENTRIES];
  always_ff @(posedge clk)
    for (int s = 0; s < 2; s++)
      if (`CORE.disp_valid[s]) fu_q[`CORE.disp_uop[s].rob] <= `CORE.dec_uop[s].fu;

  longint cycles, insns, mispredicts, branches, imiss, dmiss, loads, stores, fwds, traps;
  longint d_full, d_part, d_empty, d_recover, d_rob, d_iq, d_lsq, d_ckpt, d_preg, d_serial;
  longint c_retire, c_empty, c_recover, c_mem, c_long, c_exec, c_store;
  longint issued [4];
  longint occ_rob, occ_iq, occ_lq, occ_sq;

  // from a redirect until the first decoded instruction after it
  logic recovering_q;
  logic redirect;
  assign redirect = (`CORE.br.valid && `CORE.br.mispredict) || `CORE.flush;

  logic [1:0] v, f;
  assign v = `CORE.dec_valid;
  assign f = `CORE.dec_fire;

  // the first slot that did not go, and what it lacked on top of slot 0
  logic       s;
  logic       a0;         // slot 0 is taking resources ahead of it
  assign s  = (v[0] && !f[0]) ? 1'b0 : 1'b1;
  assign a0 = s && v[0];

  always_ff @(posedge clk) begin
    if (!rst_n || clear_i) begin
      recovering_q <= 1'b0;
      cycles <= 0; insns <= 0; mispredicts <= 0; branches <= 0; imiss <= 0; dmiss <= 0;
      loads <= 0; stores <= 0; fwds <= 0; traps <= 0;
      d_full <= 0; d_part <= 0; d_empty <= 0; d_recover <= 0; d_rob <= 0; d_iq <= 0;
      d_lsq <= 0; d_ckpt <= 0; d_preg <= 0; d_serial <= 0;
      c_retire <= 0; c_empty <= 0; c_recover <= 0; c_mem <= 0; c_long <= 0; c_exec <= 0;
      c_store <= 0;
      for (int i = 0; i < 4; i++) issued[i] <= 0;
      occ_rob <= 0; occ_iq <= 0; occ_lq <= 0; occ_sq <= 0;
    end else begin
      recovering_q <= redirect || (recovering_q && (v == 2'b00));
      cycles      <= cycles + 1;
      insns       <= insns + 64'(`CORE.commit[0].valid) + 64'(`CORE.commit[1].valid);
      branches    <= branches + 64'(`CORE.br.valid);
      mispredicts <= mispredicts + 64'(`CORE.br.valid && `CORE.br.mispredict);
      imiss       <= imiss + 64'(`CORE.ic_miss_i);
      dmiss       <= dmiss + 64'(`CORE.dc_miss_i);
      traps       <= traps + 64'(`CORE.trap);
      loads       <= loads + 64'(`CORE.commit[0].valid && `CORE.commit[0].is_ld)
                           + 64'(`CORE.commit[1].valid && `CORE.commit[1].is_ld);
      stores      <= stores + 64'(`CORE.commit[0].valid && `CORE.commit[0].is_st)
                            + 64'(`CORE.commit[1].valid && `CORE.commit[1].is_st);
      fwds        <= fwds + 64'(`CORE.u_lsu.m1_ok && `CORE.u_lsu.m1_fwd_q);
      issued[$countones(`CORE.iss_valid)] <= issued[$countones(`CORE.iss_valid)] + 1;
      occ_rob <= occ_rob + 64'(`ROB.cnt_q);
      occ_iq  <= occ_iq + 64'(IQ_ENTRIES) - 64'(`CORE.iq_free);
      occ_lq  <= occ_lq + 64'(LQ_ENTRIES) - 64'(`CORE.lq_free);
      occ_sq  <= occ_sq + 64'(SQ_ENTRIES) - 64'(`CORE.sq_free);

      // ---- dispatch view ----
      if (redirect || (recovering_q && v == 2'b00)) d_recover <= d_recover + 1;
      else if (v == 2'b00)          d_empty  <= d_empty + 1;
      else if (f == v) begin
        if (f == 2'b11)             d_full   <= d_full + 1;
        else                        d_part   <= d_part + 1;
      end
      else if (`REN.sys_q || `REN.is_sys[s] || (a0 && `REN.is_sys[0]))
                                    d_serial <= d_serial + 1;
      else if (int'(`CORE.rob_free) <= int'(a0))
                                    d_rob    <= d_rob + 1;
      else if (`REN.needs_iq[s] && int'(`CORE.iq_free) <= int'(a0 && `REN.needs_iq[0]))
                                    d_iq     <= d_iq + 1;
      else if ((`REN.is_ld[s] && int'(`CORE.lq_free) <= int'(a0 && `REN.is_ld[0])) ||
               (`REN.is_st[s] && int'(`CORE.sq_free) <= int'(a0 && `REN.is_st[0])))
                                    d_lsq    <= d_lsq + 1;
      else if (`REN.is_br[s])       d_ckpt   <= d_ckpt + 1;
      else                          d_preg   <= d_preg + 1;

      // ---- commit view ----
      if (`CORE.commit[0].valid || `CORE.trap) c_retire <= c_retire + 1;
      else if (`ROB.cnt_q == '0) begin
        if (redirect || recovering_q) c_recover <= c_recover + 1;
        else                          c_empty   <= c_empty + 1;
      end else begin
        unique case (fu_q[`ROB.head_q])
          FU_LD:          c_mem   <= c_mem + 1;
          FU_ST:          c_store <= c_store + 1;
          FU_MUL, FU_DIV: c_long  <= c_long + 1;
          default:        c_exec  <= c_exec + 1;
        endcase
      end
    end
  end

  always @(posedge clk) begin
    if (dump_i) begin
      dut_stat("cycles", cycles);
      dut_stat("instructions", insns);
      dut_stat("branches", branches);
      dut_stat("mispredicts", mispredicts);
      dut_stat("icache_misses", imiss);
      dut_stat("dcache_misses", dmiss);
      dut_stat("loads", loads);
      dut_stat("stores", stores);
      dut_stat("forwarded_loads", fwds);
      dut_stat("traps", traps);
      dut_stat("dispatch.two", d_full);
      dut_stat("dispatch.one", d_part);
      dut_stat("dispatch.front_end_empty", d_empty);
      dut_stat("dispatch.mispredict_recovery", d_recover);
      dut_stat("dispatch.rob_full", d_rob);
      dut_stat("dispatch.issue_queue_full", d_iq);
      dut_stat("dispatch.load_store_queue_full", d_lsq);
      dut_stat("dispatch.no_checkpoint", d_ckpt);
      dut_stat("dispatch.no_register", d_preg);
      dut_stat("dispatch.serialized", d_serial);
      dut_stat("commit.retiring", c_retire);
      dut_stat("commit.front_end_empty", c_empty);
      dut_stat("commit.mispredict_recovery", c_recover);
      dut_stat("commit.waiting_on_load", c_mem);
      dut_stat("commit.waiting_on_store", c_store);
      dut_stat("commit.long_latency_unit", c_long);
      dut_stat("commit.executing", c_exec);
      dut_stat("issue.0", issued[0]);
      dut_stat("issue.1", issued[1]);
      dut_stat("issue.2", issued[2]);
      dut_stat("issue.3", issued[3]);
      dut_stat("occupancy.rob", occ_rob);
      dut_stat("occupancy.issue_queue", occ_iq);
      dut_stat("occupancy.load_queue", occ_lq);
      dut_stat("occupancy.store_queue", occ_sq);
    end
  end

endmodule : stats
