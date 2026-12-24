// Map table: architectural to physical register.
//
// Holds the speculative map that rename reads and writes, the committed map,
// and one full copy per branch checkpoint. A mispredict copies a checkpoint
// back in one cycle; an exception copies the committed map.
//
// Two instructions are renamed per cycle. When slot 1 reads or overwrites
// the register slot 0 is writing, the table is a cycle behind and slot 0's
// new register is used instead.
//
// x0 has no entry: it always maps to physical register 0.

module map_table
  import ooo_pkg::*;
(
  input  logic         clk,
  input  logic         rst_n,

  input  areg_t [1:0]  rs1_i,
  input  areg_t [1:0]  rs2_i,
  input  areg_t [1:0]  rd_i,
  output preg_t [1:0]  ps1_o,
  output preg_t [1:0]  ps2_o,
  output preg_t [1:0]  pd_old_o,

  input  logic [1:0]   we_i,          // slot is renamed and writes rd
  input  logic         first_i,       // slot 0 writes rd, renamed yet or not
  input  preg_t [1:0]  pd_i,

  input  logic [1:0]   commit_we_i,
  input  areg_t [1:0]  commit_rd_i,
  input  preg_t [1:0]  commit_pd_i,

  input  logic         ckpt_we_i,
  input  ckpt_t        ckpt_id_i,
  input  logic         ckpt_slot_i,
  input  logic         restore_i,
  input  ckpt_t        restore_id_i,
  input  logic         flush_i
);

  typedef preg_t [31:1] map_t;

  map_t spec_q, commit_q;
  map_t ckpt_q [CKPTS];
  map_t map_s1, map_s2, commit_d;     // after slot 0, after slot 1

  // Read as a whole word. Yosys drops the lower bound of the word, bit 6
  // here, when a part of it is selected straight out of the array.
  map_t ckpt_rd;
  assign ckpt_rd = ckpt_q[restore_id_i];

  function automatic preg_t lookup(map_t m, areg_t a);
    preg_t p;
    p = '0;
    for (int unsigned i = 1; i < 32; i++) if (a == areg_t'(i)) p = m[i];
    return p;
  endfunction

  always_comb begin
    ps1_o[0]    = lookup(spec_q, rs1_i[0]);
    ps2_o[0]    = lookup(spec_q, rs2_i[0]);
    pd_old_o[0] = lookup(spec_q, rd_i[0]);
    ps1_o[1]    = lookup(spec_q, rs1_i[1]);
    ps2_o[1]    = lookup(spec_q, rs2_i[1]);
    pd_old_o[1] = lookup(spec_q, rd_i[1]);
    // same-group dependences
    if (first_i && (rs1_i[1] == rd_i[0])) ps1_o[1]    = pd_i[0];
    if (first_i && (rs2_i[1] == rd_i[0])) ps2_o[1]    = pd_i[0];
    if (first_i && (rd_i[1]  == rd_i[0])) pd_old_o[1] = pd_i[0];
  end

  always_comb begin
    for (int unsigned i = 1; i < 32; i++) begin
      map_s1[i]   = (we_i[0] && (rd_i[0] == areg_t'(i))) ? pd_i[0] : spec_q[i];
      map_s2[i]   = (we_i[1] && (rd_i[1] == areg_t'(i))) ? pd_i[1] : map_s1[i];
      commit_d[i] = (commit_we_i[1] && (commit_rd_i[1] == areg_t'(i))) ? commit_pd_i[1]
                  : (commit_we_i[0] && (commit_rd_i[0] == areg_t'(i))) ? commit_pd_i[0]
                  : commit_q[i];
    end
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      for (int i = 1; i < 32; i++) begin
        spec_q[i]   <= preg_t'(i);
        commit_q[i] <= preg_t'(i);
      end
    end else begin
      // entry by entry, so that one that is not written is not clocked
      for (int unsigned i = 1; i < 32; i++) begin
        if ((commit_we_i[0] && (commit_rd_i[0] == areg_t'(i))) ||
            (commit_we_i[1] && (commit_rd_i[1] == areg_t'(i)))) commit_q[i] <= commit_d[i];
        if (flush_i || restore_i || (we_i[0] && (rd_i[0] == areg_t'(i)))
                                 || (we_i[1] && (rd_i[1] == areg_t'(i))))
          spec_q[i] <= flush_i   ? commit_d[i]
                     : restore_i ? ckpt_rd[i]
                                 : map_s2[i];
      end
    end
  end

  always_ff @(posedge clk) begin // no-reset: written before the branch can resolve
    for (int unsigned c = 0; c < CKPTS; c++)
      if (ckpt_we_i && (ckpt_id_i == ckpt_t'(c)))
        ckpt_q[c] <= ckpt_slot_i ? map_s2 : map_s1;
  end

endmodule : map_table
