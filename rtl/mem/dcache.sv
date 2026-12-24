// Data cache: 4 KB, direct mapped, 32-byte lines, write-back, blocking.
//
// One request per cycle, answered in the next. A load that hits returns its
// word. A load that misses gets "no hit" and starts a refill unless the
// load/store unit says not to; the load comes back when the refill is done.
//
// A store reads the tag first and writes in the following cycle, so it holds
// the port for two. A store that misses is kept here and finishes after the
// refill: stores have committed and are never dropped.
//
// A dirty victim is read out beat by beat and written to memory before the
// refill starts.

module dcache
  import ooo_pkg::*;
(
  input  logic              clk,
  input  logic              rst_n,

  input  logic              req_valid_i,
  output logic              ld_ready_o,
  output logic              st_ready_o,
  input  logic              req_we_i,
  input  logic [31:2]       req_addr_i,
  input  logic [31:0]       req_wdata_i,
  input  logic [3:0]        req_be_i,
  input  logic              s1_kill_i,        // loads only
  output logic              resp_hit_o,       // load in S1 hit
  output logic [31:0]       resp_data_o,
  output logic              store_done_o,
  output logic              miss_o,

  output logic              mem_req_valid_o,
  input  logic              mem_req_ready_i,
  output logic              mem_req_we_o,
  output logic [31:3]       mem_req_addr_o,
  output logic [BUS_W-1:0]  mem_req_wdata_o,
  input  logic              mem_resp_valid_i,
  input  logic [BUS_W-1:0]  mem_resp_data_i
);

  localparam int unsigned TAG_BITS = 8 * ((CTAG_W + 7) / 8);

  typedef enum logic [2:0] {IDLE, EV_READ, EV_SEND, REQ, FILL, ST_WRITE} state_t;
  state_t               state_q;
  logic [LINES-1:0]     valid_q, dirty_q;

  logic                 s1_valid_q, s1_we_q;
  logic [31:2]          s1_addr_q;
  logic [31:0]          s1_wdata_q;
  logic [3:0]           s1_be_q;

  // the request being refilled. A load may follow a missing load into S1, so
  // this cannot be the S1 register
  logic [31:2]          m_addr_q;
  logic                 m_we_q;
  logic [31:0]          m_wdata_q;
  logic [3:0]           m_be_q;
  logic [CTAG_W-1:0]    v_tag_q;
  logic [BEAT_W-1:0]    beat_q;

  logic                 fire, hit, st_hit, fill_we, fill_last, last_beat;
  logic [SET_W-1:0]     s1_set, m_set;
  logic [TAG_BITS-1:0]  tag_r;
  logic [BUS_W-1:0]     data_r;

  assign s1_set = s1_addr_q[OFF_W +: SET_W];
  assign m_set  = m_addr_q[OFF_W +: SET_W];

  assign hit = valid_q[s1_set] && (tag_r[CTAG_W-1:0] == s1_addr_q[31 -: CTAG_W]);

  assign resp_hit_o  = s1_valid_q && !s1_we_q && hit;
  assign resp_data_o = s1_addr_q[2] ? data_r[63:32] : data_r[31:0];
  assign st_hit      = s1_valid_q && s1_we_q && hit;
  assign miss_o      = (state_q == IDLE) && s1_valid_q && !hit && (s1_we_q || !s1_kill_i);

  // A load can follow a load every cycle. A store waits until S1 is empty: the
  // load ahead of it may miss, and the store would be left in S1 with the port
  // gone.
  assign ld_ready_o  = (state_q == IDLE) && !(s1_valid_q && s1_we_q);
  assign st_ready_o  = (state_q == IDLE) && !s1_valid_q;
  assign fire        = req_valid_i && (req_we_i ? st_ready_o : ld_ready_o);
  assign last_beat   = (beat_q == BEAT_W'(BEATS - 1));
  assign fill_we     = (state_q == FILL) && mem_resp_valid_i;
  assign fill_last   = fill_we && last_beat;

  assign store_done_o = st_hit || (state_q == ST_WRITE);

  // ---- data array port ----
  logic                        d_en, d_we;
  logic [SET_W+BEAT_W-1:0]     d_addr;
  logic [BUS_W-1:0]            d_wdata;
  logic [BUS_W/8-1:0]          d_mask;
  always_comb begin
    d_en    = fire;
    d_we    = 1'b0;
    d_addr  = req_addr_i[3 +: SET_W + BEAT_W];
    d_wdata = {2{s1_wdata_q}};
    d_mask  = s1_addr_q[2] ? {s1_be_q, 4'd0} : {4'd0, s1_be_q};
    if (st_hit) begin
      d_en   = 1'b1;
      d_we   = 1'b1;
      d_addr = s1_addr_q[3 +: SET_W + BEAT_W];
    end else if (state_q == EV_READ) begin
      d_en   = 1'b1;
      d_addr = {m_set, beat_q};
    end else if (fill_we) begin
      d_en    = 1'b1;
      d_we    = 1'b1;
      d_addr  = {m_set, beat_q};
      d_wdata = mem_resp_data_i;
      d_mask  = '1;
    end else if (state_q == ST_WRITE) begin
      d_en    = 1'b1;
      d_we    = 1'b1;
      d_addr  = m_addr_q[3 +: SET_W + BEAT_W];
      d_wdata = {2{m_wdata_q}};
      d_mask  = m_addr_q[2] ? {m_be_q, 4'd0} : {4'd0, m_be_q};
    end
  end

  sram_1rw #(.WIDTH(BUS_W), .DEPTH(LINES * BEATS)) u_data (
    .clk, .en_i(d_en), .we_i(d_we), .addr_i(d_addr), .wdata_i(d_wdata),
    .wmask_i(d_mask), .rdata_o(data_r)
  );
  sram_1rw #(.WIDTH(TAG_BITS), .DEPTH(LINES)) u_tag (
    .clk,
    .en_i    (fire || fill_last),
    .we_i    (fill_last),
    .addr_i  (fill_last ? m_set : req_addr_i[OFF_W +: SET_W]),
    .wdata_i (TAG_BITS'(m_addr_q[31 -: CTAG_W])),
    .wmask_i ('1),
    .rdata_o (tag_r)
  );

  // ---- memory port ----
  assign mem_req_valid_o = (state_q == EV_SEND) || (state_q == REQ);
  assign mem_req_we_o    = (state_q == EV_SEND);
  assign mem_req_addr_o  = (state_q == EV_SEND) ? {v_tag_q, m_set, beat_q}
                                                : {m_addr_q[31:OFF_W], {BEAT_W{1'b0}}};
  assign mem_req_wdata_o = data_r;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state_q    <= IDLE;
      valid_q    <= '0;
      dirty_q    <= '0;
      s1_valid_q <= 1'b0;
      beat_q     <= '0;
    end else begin
      s1_valid_q <= fire;
      if (st_hit) dirty_q[s1_set] <= 1'b1;
      unique case (state_q)
        IDLE: if (miss_o) begin
          beat_q  <= '0;
          state_q <= (valid_q[s1_set] && dirty_q[s1_set]) ? EV_READ : REQ;
        end
        EV_READ: begin
          valid_q[m_set] <= 1'b0;
          state_q <= EV_SEND;
        end
        EV_SEND: if (mem_req_ready_i) begin
          beat_q  <= beat_q + BEAT_W'(1);
          state_q <= last_beat ? REQ : EV_READ;
        end
        REQ: if (mem_req_ready_i) begin
          valid_q[m_set] <= 1'b0;
          state_q <= FILL;
        end
        FILL: if (fill_we) begin
          beat_q <= beat_q + BEAT_W'(1);
          if (last_beat) begin
            valid_q[m_set] <= 1'b1;
            dirty_q[m_set] <= 1'b0;
            state_q <= m_we_q ? ST_WRITE : IDLE;
          end
        end
        default: begin   // ST_WRITE
          dirty_q[m_set] <= 1'b1;
          state_q <= IDLE;
        end
      endcase
    end
  end

  always_ff @(posedge clk) begin // no-reset: qualified by s1_valid_q and state_q
    if (fire) begin
      s1_we_q    <= req_we_i;
      s1_addr_q  <= req_addr_i;
      s1_wdata_q <= req_wdata_i;
      s1_be_q    <= req_be_i;
    end
    if (miss_o) begin
      m_we_q    <= s1_we_q;
      m_addr_q  <= s1_addr_q;
      m_wdata_q <= s1_wdata_q;
      m_be_q    <= s1_be_q;
      v_tag_q   <= tag_r[CTAG_W-1:0];
    end
  end

  logic unused;
  assign unused = ^tag_r;

`ifndef SYNTHESIS
  a_dc_store_alone : assert property (@(posedge clk) disable iff (!rst_n)
    s1_valid_q && s1_we_q |-> (state_q == IDLE))
    else $error("dcache: a store reached S1 during a refill");
`endif

endmodule : dcache
