// Instruction cache: 4 KB, direct mapped, 32-byte lines, blocking.
//
// A request reads the tag and data SRAMs; the next cycle says hit or not and
// gives the 8-byte fetch group. A miss refills the line in four beats and
// then accepts requests again. Fetch asks for the group a second time; there
// is no bypass from the refill.
//
// A miss seen in the cycle of a redirect is dropped. A refill that has
// started always completes: the line it brings is correct, only maybe not
// needed.

module icache
  import ooo_pkg::*;
(
  input  logic              clk,
  input  logic              rst_n,

  input  logic              req_valid_i,
  output logic              req_ready_o,
  input  logic [31:3]       req_addr_i,
  input  logic              kill_i,
  output logic              resp_hit_o,
  output logic [63:0]       resp_data_o,
  output logic              miss_o,          // a refill starts

  output logic              mem_req_valid_o,
  input  logic              mem_req_ready_i,
  output logic [31:OFF_W]   mem_req_line_o,
  input  logic              mem_resp_valid_i,
  input  logic [BUS_W-1:0]  mem_resp_data_i
);

  localparam int unsigned TAG_BITS = 8 * ((CTAG_W + 7) / 8);

  typedef enum logic [1:0] {IDLE, REQ, FILL} state_t;
  state_t               state_q;
  logic [LINES-1:0]     valid_q;
  logic                 s1_valid_q;
  logic [31:3]          s1_addr_q;
  logic [31:OFF_W]      miss_line_q;
  logic [BEAT_W-1:0]    beat_q;

  logic                 fire, fill_we, fill_last;
  logic [SET_W-1:0]     req_set, s1_set, miss_set;
  logic [TAG_BITS-1:0]  tag_r;

  assign req_set  = req_addr_i[OFF_W +: SET_W];
  assign s1_set   = s1_addr_q[OFF_W +: SET_W];
  assign miss_set = miss_line_q[OFF_W +: SET_W];

  assign fire      = req_valid_i && req_ready_o;
  assign fill_we   = (state_q == FILL) && mem_resp_valid_i;
  assign fill_last = fill_we && (beat_q == BEAT_W'(BEATS - 1));

  assign resp_hit_o = s1_valid_q && valid_q[s1_set]
                   && (tag_r[CTAG_W-1:0] == s1_addr_q[31 -: CTAG_W]);
  assign miss_o     = s1_valid_q && !resp_hit_o && !kill_i;

  assign req_ready_o     = (state_q == IDLE) && !miss_o;
  assign mem_req_valid_o = (state_q == REQ);
  assign mem_req_line_o  = miss_line_q;

  sram_1rw #(.WIDTH(BUS_W), .DEPTH(LINES * BEATS)) u_data (
    .clk,
    .en_i    (fire || fill_we),
    .we_i    (fill_we),
    .addr_i  (fill_we ? {miss_set, beat_q} : req_addr_i[3 +: SET_W + BEAT_W]),
    .wdata_i (mem_resp_data_i),
    .wmask_i ('1),
    .rdata_o (resp_data_o)
  );
  sram_1rw #(.WIDTH(TAG_BITS), .DEPTH(LINES)) u_tag (
    .clk,
    .en_i    (fire || fill_last),
    .we_i    (fill_last),
    .addr_i  (fill_last ? miss_set : req_set),
    .wdata_i (TAG_BITS'(miss_line_q[31 -: CTAG_W])),
    .wmask_i ('1),
    .rdata_o (tag_r)
  );

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state_q    <= IDLE;
      valid_q    <= '0;
      s1_valid_q <= 1'b0;
      beat_q     <= '0;
    end else begin
      s1_valid_q <= fire;
      unique case (state_q)
        IDLE: if (miss_o) begin
          state_q         <= REQ;
          valid_q[s1_set] <= 1'b0;
        end
        REQ: if (mem_req_ready_i) begin
          state_q <= FILL;
          beat_q  <= '0;
        end
        default: if (fill_we) begin
          beat_q <= beat_q + BEAT_W'(1);
          if (fill_last) begin
            state_q           <= IDLE;
            valid_q[miss_set] <= 1'b1;
          end
        end
      endcase
    end
  end
  always_ff @(posedge clk) begin // no-reset: qualified by s1_valid_q and state_q
    if (fire)   s1_addr_q   <= req_addr_i;
    if (miss_o) miss_line_q <= s1_addr_q[31:OFF_W];
  end

  logic unused;
  assign unused = ^{tag_r, s1_addr_q};

endmodule : icache
