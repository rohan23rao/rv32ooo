// Sizes and shared types.
//
// Every size can be overridden with a define (+define+OOO_ROB=8), which is
// how the tiny configurations of the test suite are built.

`ifndef OOO_NPHYS
`define OOO_NPHYS 64
`endif
`ifndef OOO_ROB
`define OOO_ROB 32
`endif
`ifndef OOO_IQ
`define OOO_IQ 16
`endif
`ifndef OOO_LQ
`define OOO_LQ 8
`endif
`ifndef OOO_SQ
`define OOO_SQ 8
`endif
`ifndef OOO_CKPT
`define OOO_CKPT 4
`endif
`ifndef OOO_IN_ORDER
`define OOO_IN_ORDER 0
`endif

package ooo_pkg;

  // ---- sizes ----
  localparam int unsigned XLEN        = 32;
  localparam int unsigned WIDTH       = 2;           // fetch, rename, commit
  localparam int unsigned NPHYS       = `OOO_NPHYS;  // physical registers
  localparam int unsigned ROB_ENTRIES = `OOO_ROB;
  localparam int unsigned IQ_ENTRIES  = `OOO_IQ;
  localparam int unsigned LQ_ENTRIES  = `OOO_LQ;
  localparam int unsigned SQ_ENTRIES  = `OOO_SQ;
  localparam int unsigned CKPTS       = `OOO_CKPT;   // branch checkpoints
  localparam int unsigned FB_ENTRIES  = 8;           // fetch buffer
  localparam int unsigned BTB_ENTRIES = 64;          // two banks of 32
  localparam int unsigned PHT_ENTRIES = 256;         // two banks of 128
  localparam int unsigned RAS_ENTRIES = 8;
  localparam int unsigned BTB_TAG_W   = 12;

  // Issue strictly in program order. Same core, same widths: the baseline
  // for "what did out-of-order buy".
  localparam bit IN_ORDER_ISSUE = (`OOO_IN_ORDER != 0);

  localparam logic [31:0] RESET_PC = 32'h8000_0000;

  // ---- caches ----
  localparam int unsigned CACHE_BYTES = 4096;        // each, direct mapped
  localparam int unsigned LINE_BYTES  = 32;
  localparam int unsigned BUS_W       = 64;
  localparam int unsigned OFF_W       = $clog2(LINE_BYTES);
  localparam int unsigned LINES       = CACHE_BYTES / LINE_BYTES;
  localparam int unsigned SET_W       = $clog2(LINES);
  localparam int unsigned CTAG_W      = XLEN - SET_W - OFF_W;
  localparam int unsigned BEATS       = LINE_BYTES * 8 / BUS_W;
  localparam int unsigned BEAT_W      = $clog2(BEATS);

  // ---- index widths ----
  localparam int unsigned PREG_W = $clog2(NPHYS);
  localparam int unsigned ROB_W  = $clog2(ROB_ENTRIES);
  localparam int unsigned LQ_W   = $clog2(LQ_ENTRIES);
  localparam int unsigned SQ_W   = $clog2(SQ_ENTRIES);
  localparam int unsigned CKPT_W = (CKPTS > 1) ? $clog2(CKPTS) : 1;
  localparam int unsigned GHR_W  = $clog2(PHT_ENTRIES / 2);
  localparam int unsigned RAS_W  = $clog2(RAS_ENTRIES);

  typedef logic [31:2]        pc_t;     // instructions are always word aligned
  typedef logic [4:0]         areg_t;
  typedef logic [PREG_W-1:0]  preg_t;
  typedef logic [ROB_W-1:0]   rob_idx_t;
  typedef logic [LQ_W-1:0]    lq_idx_t;
  typedef logic [SQ_W-1:0]    sq_idx_t;
  typedef logic [CKPT_W-1:0]  ckpt_t;
  typedef logic [CKPTS-1:0]   br_mask_t;  // unresolved branches older than me
  typedef logic [GHR_W-1:0]   ghr_t;
  typedef logic [RAS_W-1:0]   ras_ptr_t;

  // ---- operations ----
  typedef enum logic [2:0] {
    FU_ALU, FU_BR, FU_CSR, FU_MUL, FU_DIV, FU_LD, FU_ST, FU_NONE
  } fu_t;

  typedef enum logic [3:0] {
    ALU_ADD, ALU_SUB, ALU_SLL, ALU_SLT, ALU_SLTU,
    ALU_XOR, ALU_SRL, ALU_SRA, ALU_OR,  ALU_AND
  } alu_op_t;

  typedef enum logic [3:0] {
    EXC_IADDR_MISALIGNED = 4'd0,
    EXC_ILLEGAL          = 4'd2,
    EXC_BREAKPOINT       = 4'd3,
    EXC_LOAD_MISALIGNED  = 4'd4,
    EXC_STORE_MISALIGNED = 4'd6,
    EXC_ECALL_M          = 4'd11
  } exc_cause_t;

  // ---- front end ----
  typedef struct packed {
    pc_t         pc;
    logic [31:0] insn;
    logic        is_call;   // found while the word is written into the buffer:
    logic        is_ret;    // they decide how many entries decode takes
    logic        pred_taken;
    pc_t         pred_tgt;
    ghr_t        ghr;       // history before this instruction
    ghr_t        pht_idx;
  } fb_entry_t;

  // One decoded instruction, between decode and rename.
  typedef struct packed {
    pc_t         pc;
    logic [31:0] insn;
    fu_t         fu;
    alu_op_t     alu_op;
    logic [2:0]  funct3;
    areg_t       rs1;       // x0 when the source is not used
    areg_t       rs2;
    areg_t       rd;
    logic        wr;        // writes rd, never set for x0
    logic [31:0] imm;
    logic        op1_pc;
    logic        op2_imm;
    logic        is_jalr;
    logic        is_br;     // takes a checkpoint: conditional branch or jalr
    logic        is_sys;    // csr or mret: runs alone
    logic        is_mret;
    logic        pred_taken;
    pc_t         pred_tgt;
    ghr_t        ghr;
    ghr_t        pht_idx;
    ras_ptr_t    ras_ptr;   // return stack after this instruction
    pc_t         ras_top;
    logic        exc;
    exc_cause_t  cause;
    logic [31:0] tval;
  } uop_t;

  // ---- back end ----
  // What an issue-queue entry carries to execution.
  typedef struct packed {
    fu_t         fu;
    alu_op_t     alu_op;
    logic [2:0]  funct3;
    pc_t         pc;
    logic [31:0] imm;
    logic        op1_pc;
    logic        op2_imm;
    logic        is_jalr;
    logic        pred_taken;
    pc_t         pred_tgt;
    ckpt_t       ckpt;
    logic        wr;
    preg_t       pd;
    preg_t       ps1;
    preg_t       ps2;
    rob_idx_t    rob;
    lq_idx_t     lq;
    sq_idx_t     sq;
  } iq_uop_t;

  // What a branch turned out to be. Broadcast from a register, in the cycle
  // after the one it was compared in.
  typedef struct packed {
    logic        valid;
    logic        mispredict;
    ckpt_t       ckpt;
    rob_idx_t    rob;
    pc_t         target;    // where to fetch from after a mispredict
    logic        is_jalr;
    logic        taken;
    pc_t         pc;
    pc_t         br_tgt;    // taken target, for the BTB
  } br_res_t;

  // Result bus: register write, or just completion when wr is 0.
  typedef struct packed {
    logic        valid;
    logic        wr;
    preg_t       pd;
    rob_idx_t    rob;
    logic [31:0] data;
  } wb_t;

  typedef struct packed {
    logic        valid;
    preg_t       pd;
  } wake_t;

  typedef struct packed {
    logic        valid;
    rob_idx_t    rob;
    exc_cause_t  cause;
    logic [31:0] tval;
  } exc_t;

  // One retiring instruction.
  typedef struct packed {
    logic        valid;
    logic        wr;
    areg_t       rd;
    preg_t       pd;
    preg_t       pd_old;
    logic        is_ld;
    logic        is_st;
  } commit_t;

  // Calls and returns by the link registers of the calling convention, x1 and
  // x5. {call, return}
  function automatic logic [1:0] pre_decode(logic [31:0] insn);
    logic jal, jalr, link_rd, link_rs1;
    jal      = (insn[6:0] == 7'b1101111);
    jalr     = (insn[6:0] == 7'b1100111) && (insn[14:12] == 3'b000);
    link_rd  = (insn[11:7] == 5'd1) || (insn[11:7] == 5'd5);
    link_rs1 = (insn[19:15] == 5'd1) || (insn[19:15] == 5'd5);
    return {(jal || jalr) && link_rd, jalr && link_rs1 && !link_rd};
  endfunction

  // a + b == k without adding. If all lower bits agree, the carry into bit i
  // can be read off the operands and k at bit i-1, so every bit is checked on
  // its own and nothing ripples.
  function automatic logic sum_eq(logic [31:0] a, logic [31:0] b, logic [31:0] k);
    logic [31:0] carry;
    carry = {(a[30:0] & b[30:0]) | ((a[30:0] | b[30:0]) & ~k[30:0]), 1'b0};
    return (a ^ b ^ k ^ carry) == '0;
  endfunction

  // Killed by the branch resolving now: its bit is in my mask.
  function automatic logic br_kill(br_res_t r, br_mask_t m);
    return r.valid && r.mispredict && m[r.ckpt];
  endfunction

  // Mask with the branch resolving now removed.
  function automatic br_mask_t br_clear(br_res_t r, br_mask_t m);
    br_mask_t c;
    c = m;
    if (r.valid) c[r.ckpt] = 1'b0;
    return c;
  endfunction

  // CSR addresses this core has.
  localparam logic [11:0] CSR_MSTATUS   = 12'h300;
  localparam logic [11:0] CSR_MTVEC     = 12'h305;
  localparam logic [11:0] CSR_MEPC      = 12'h341;
  localparam logic [11:0] CSR_MCAUSE    = 12'h342;
  localparam logic [11:0] CSR_MTVAL     = 12'h343;
  localparam logic [11:0] CSR_MCYCLE    = 12'hB00;
  localparam logic [11:0] CSR_MINSTRET  = 12'hB02;
  localparam logic [11:0] CSR_MHPM3     = 12'hB03;  // branch mispredicts
  localparam logic [11:0] CSR_MHPM4     = 12'hB04;  // D-cache misses
  localparam logic [11:0] CSR_MHPM5     = 12'hB05;  // I-cache misses
  localparam logic [11:0] CSR_MCYCLEH   = 12'hB80;
  localparam logic [11:0] CSR_MINSTRETH = 12'hB82;

  function automatic logic csr_exists(logic [11:0] a);
    return a inside {CSR_MSTATUS, CSR_MTVEC, CSR_MEPC, CSR_MCAUSE, CSR_MTVAL,
                     CSR_MCYCLE, CSR_MINSTRET, CSR_MHPM3, CSR_MHPM4, CSR_MHPM5,
                     CSR_MCYCLEH, CSR_MINSTRETH};
  endfunction

endpackage : ooo_pkg
