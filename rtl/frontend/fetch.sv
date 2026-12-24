// Fetch: program counter, prediction, I-cache request, fetch buffer.
//
//   F0  pc_q goes to the cache and to the predictor; the predicted next pc
//       is back in pc_q at the end of the cycle
//   F1  the cache answers; a hit puts up to two instructions in the buffer,
//       a miss sends pc_q back to this group and waits for the refill
//
// F0 only starts a group when the buffer has room for it and for the one
// ahead of it in F1, so F1 never has to hold.

module fetch
  import ooo_pkg::*;
(
  input  logic             clk,
  input  logic             rst_n,

  // redirects, already prioritised
  input  logic             redirect_i,
  input  pc_t              redirect_pc_i,
  input  logic             redirect_ghr_we_i,
  input  ghr_t             redirect_ghr_i,

  // I-cache
  output logic             ic_req_valid_o,
  input  logic             ic_req_ready_i,
  output logic [31:3]      ic_req_addr_o,
  input  logic             ic_resp_hit_i,
  input  logic [63:0]      ic_resp_data_i,
  output logic             ic_kill_o,       // drop a miss seen in F1

  // predictor
  output logic [31:3]      bp_grp_o,
  output ghr_t             bp_ghr_o,
  input  logic [1:0]       bp_hit_i,
  input  logic [1:0]       bp_cond_i,
  input  logic [1:0]       bp_taken_i,
  input  pc_t  [1:0]       bp_tgt_i,
  input  ghr_t             bp_pht_idx_i,

  // to decode
  output logic [1:0]       fb_valid_o,
  output fb_entry_t [1:0]  fb_data_o,
  input  logic [1:0]       fb_pop_i
);

  localparam int unsigned CNT_W = $clog2(FB_ENTRIES + 1);

  pc_t  pc_q;
  ghr_t ghr_q;

  logic             f1_valid_q;
  pc_t              f1_pc_q;
  ghr_t             f1_ghr_q;
  logic [1:0]       f1_slot_q;
  fb_entry_t [1:0]  f1_ent_q;

  logic [CNT_W-1:0] fb_count;
  logic             f0_fire, f1_miss;

  // ---- F0 ----
  logic [1:0]       slot;       // slots of the group that are fetched
  logic [1:0]       slot_cond;  // of those, known conditional branches
  ghr_t             ghr_s1;     // history before slot 1
  ghr_t             ghr_next;
  pc_t              pc_next;

  assign bp_grp_o = pc_q[31:3];
  assign bp_ghr_o = ghr_q;

  assign slot[0]   = !pc_q[2];
  assign slot[1]   = !(slot[0] && bp_taken_i[0]);
  assign slot_cond = slot & bp_hit_i & bp_cond_i;
  assign ghr_s1    = slot_cond[0] ? {ghr_q[GHR_W-2:0], bp_taken_i[0]} : ghr_q;
  assign ghr_next  = slot_cond[1] ? {ghr_s1[GHR_W-2:0], bp_taken_i[1]} : ghr_s1;

  always_comb begin
    if (slot[0] && bp_taken_i[0])      pc_next = bp_tgt_i[0];
    else if (slot[1] && bp_taken_i[1]) pc_next = bp_tgt_i[1];
    else                               pc_next = {pc_q[31:3] + 29'd1, 1'b0};
  end

  assign ic_req_valid_o = (fb_count <= CNT_W'(FB_ENTRIES - 4)) && !redirect_i && !f1_miss;
  assign ic_req_addr_o  = pc_q[31:3];
  assign f0_fire        = ic_req_valid_o && ic_req_ready_i;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      pc_q  <= RESET_PC[31:2];
      ghr_q <= '0;
    end else if (redirect_i) begin
      pc_q <= redirect_pc_i;
      if (redirect_ghr_we_i) ghr_q <= redirect_ghr_i;
    end else if (f1_miss) begin
      pc_q  <= f1_pc_q;
      ghr_q <= f1_ghr_q;
    end else if (f0_fire) begin
      pc_q  <= pc_next;
      ghr_q <= ghr_next;
    end
  end

  // ---- F1 ----
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) f1_valid_q <= 1'b0;
    else        f1_valid_q <= f0_fire;
  end

  always_ff @(posedge clk) begin // no-reset: qualified by f1_valid_q
    if (f0_fire) begin
      f1_pc_q   <= pc_q;
      f1_ghr_q  <= ghr_q;
      f1_slot_q <= slot;
      for (int s = 0; s < 2; s++) begin
        f1_ent_q[s].pc         <= {pc_q[31:3], s[0]};
        f1_ent_q[s].insn       <= '0;
        f1_ent_q[s].is_call    <= 1'b0;
        f1_ent_q[s].is_ret     <= 1'b0;
        f1_ent_q[s].pred_taken <= bp_taken_i[s];
        f1_ent_q[s].pred_tgt   <= bp_tgt_i[s];
        f1_ent_q[s].ghr        <= (s == 0) ? ghr_q : ghr_s1;
        f1_ent_q[s].pht_idx    <= bp_pht_idx_i;
      end
    end
  end

  assign f1_miss   = f1_valid_q && !ic_resp_hit_i;
  assign ic_kill_o = redirect_i;

  fb_entry_t [1:0] fb_wdata;
  always_comb begin
    fb_wdata = f1_ent_q;
    fb_wdata[0].insn = ic_resp_data_i[31:0];
    fb_wdata[1].insn = ic_resp_data_i[63:32];
    for (int s = 0; s < 2; s++)
      {fb_wdata[s].is_call, fb_wdata[s].is_ret} = pre_decode(fb_wdata[s].insn);
  end

  fetch_buffer u_fb (
    .clk, .rst_n,
    .flush_i    (redirect_i),
    .wr_valid_i (f1_slot_q & {2{f1_valid_q && ic_resp_hit_i && !redirect_i}}),
    .wr_data_i  (fb_wdata),
    .rd_valid_o (fb_valid_o),
    .rd_data_o  (fb_data_o),
    .rd_pop_i   (redirect_i ? 2'd0 : fb_pop_i),
    .count_o    (fb_count)
  );

endmodule : fetch
