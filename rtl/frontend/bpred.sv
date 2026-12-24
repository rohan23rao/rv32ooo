// Direction and target prediction: a branch target buffer and gshare.
//
// Both slots of a fetch group are looked up in one cycle, so each table has
// two banks selected by pc[2]. A slot is predicted taken when the BTB knows
// it and it is either unconditional or its gshare counter says taken. A
// branch the BTB does not know is not taken.
//
// Written when a branch resolves, not when it commits. A wrong-path branch
// can train the tables; that costs accuracy, never correctness.

module bpred
  import ooo_pkg::*;
(
  input  logic              clk,
  input  logic              rst_n,

  // lookup, combinational
  input  logic [31:3]       grp_i,           // fetch group address
  input  ghr_t              ghr_i,
  output logic [1:0]        hit_o,
  output logic [1:0]        cond_o,
  output logic [1:0]        taken_o,
  output pc_t  [1:0]        tgt_o,
  output ghr_t              pht_idx_o,

  // BTB write
  input  logic              btb_we_i,
  input  pc_t               btb_pc_i,
  input  pc_t               btb_tgt_i,
  input  logic              btb_cond_i,

  // gshare update
  input  logic              pht_we_i,
  input  logic              pht_bank_i,
  input  ghr_t              pht_idx_i,
  input  logic              pht_taken_i
);

  localparam int unsigned SETS = BTB_ENTRIES / 2;
  localparam int unsigned IDX  = $clog2(SETS);

  logic [SETS-1:0]          val_q  [2];
  logic [SETS-1:0]          cond_q [2];
  logic [BTB_TAG_W-1:0]     tag_q  [2][SETS];
  pc_t                      tgt_q  [2][SETS];
  logic [1:0]               pht_q  [2][PHT_ENTRIES/2];

  logic [IDX-1:0]       rd_set, wr_set;
  logic [BTB_TAG_W-1:0] rd_tag, wr_tag;

  assign rd_set = grp_i[3 +: IDX];
  assign rd_tag = grp_i[3 + IDX +: BTB_TAG_W];
  assign wr_set = btb_pc_i[3 +: IDX];
  assign wr_tag = btb_pc_i[3 + IDX +: BTB_TAG_W];

  assign pht_idx_o = grp_i[3 +: GHR_W] ^ ghr_i;

  always_comb begin
    for (int b = 0; b < 2; b++) begin
      hit_o[b]   = val_q[b][rd_set] && (tag_q[b][rd_set] == rd_tag);
      cond_o[b]  = cond_q[b][rd_set];
      tgt_o[b]   = tgt_q[b][rd_set];
      taken_o[b] = hit_o[b] && (!cond_o[b] || pht_q[b][pht_idx_o][1]);
    end
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      for (int b = 0; b < 2; b++) val_q[b] <= '0;
    end else if (btb_we_i) begin
      val_q[btb_pc_i[2]][wr_set] <= 1'b1;
    end
  end

  always_ff @(posedge clk) begin // no-reset: read only behind val_q
    for (int b = 0; b < 2; b++) begin
      for (int s = 0; s < SETS; s++) begin
        if (btb_we_i && (btb_pc_i[2] == b[0]) && (wr_set == IDX'(s))) begin
          tag_q[b][s]  <= wr_tag;
          tgt_q[b][s]  <= btb_tgt_i;
          cond_q[b][s] <= btb_cond_i;
        end
      end
    end
  end

  // two-bit saturating counters, reset to weakly taken: a branch is only in
  // the BTB because it was taken before
  logic [1:0] ctr, ctr_d;
  assign ctr   = pht_q[pht_bank_i][pht_idx_i];
  assign ctr_d = pht_taken_i ? ((ctr == 2'b11) ? ctr : ctr + 2'b01)
                             : ((ctr == 2'b00) ? ctr : ctr - 2'b01);

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      for (int b = 0; b < 2; b++)
        for (int i = 0; i < PHT_ENTRIES / 2; i++) pht_q[b][i] <= 2'b10;
    end else if (pht_we_i) begin
      pht_q[pht_bank_i][pht_idx_i] <= ctr_d;
    end
  end

  logic unused;
  assign unused = ^{grp_i[31:3+IDX+BTB_TAG_W], 1'b0};

endmodule : bpred
