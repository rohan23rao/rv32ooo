// Environment for the riscv-tests sources: machine mode only, and only the
// CSRs this core has. The upstream one writes supervisor and PMP registers.
#ifndef RISCV_TEST_H
#define RISCV_TEST_H

#define RVTEST_RV32U .macro init; .endm
#define RVTEST_RV64U RVTEST_RV32U
#define TESTNUM gp

#define RVTEST_CODE_BEGIN                                  \
        .section .text.init;                               \
        .align 6;                                          \
        .globl _start;                                     \
_start: .irp r,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31; \
        li x\r, 0;                                         \
        .endr;                                             \
        la t0, trap_entry;                                 \
        csrw mtvec, t0;                                    \
        j 1f;                                              \
        .align 2;                                          \
trap_entry:                                                \
        /* a test that wants no trap got one */            \
        li a0, 1337;                                       \
        j write_tohost;                                    \
write_tohost:                                              \
        la t0, tohost;                                     \
        sw a0, 0(t0);                                      \
        j write_tohost;                                    \
1:      init

#define RVTEST_CODE_END  unimp
#define RVTEST_PASS      li a0, 1; j write_tohost;
#define RVTEST_FAIL      sll a0, gp, 1; or a0, a0, 1; j write_tohost;

#define EXTRA_DATA
#define RVTEST_DATA_BEGIN                                  \
        EXTRA_DATA                                         \
        .pushsection .tohost,"aw",@progbits;               \
        .align 6; .global tohost; tohost: .dword 0;        \
        .popsection;                                       \
        .align 4; .global begin_signature; begin_signature:
#define RVTEST_DATA_END .align 4; .global end_signature; end_signature:

#endif
