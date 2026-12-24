// A trap taken while committed stores are still in the store queue. They have
// committed, so the flush must leave them alone: each goes to a line that is
// not in the cache, and the trap follows at once.
#include "trap_env.h"

main:   li s0, 0
        la s1, area
        li s2, 8
round:  li t1, 32               // every round and every store a new line
        mul t1, t1, s0
        add s3, s1, t1
        addi s4, s0, 0x55
        sw s4, 0(s3)
        sw s4, 256(s3)
        sw s4, 512(s3)
        sw s4, 768(s3)
        ecall                   // the handler reads and writes memory too
        lw t0, 0(s3)
        lw t1, 256(s3)
        lw t2, 512(s3)
        lw t3, 768(s3)
        li gp, 2
        bne t0, s4, fail
        bne t1, s4, fail
        bne t2, s4, fail
        bne t3, s4, fail
        addi s0, s0, 1
        bne s0, s2, round
        CHECK_TRAP(8, 3, 11, 0)
        // and an exception found late, with stores behind it as well
        li gp, 4
        la t5, area + 1024
        li t6, 7
        sw t6, 0(t5)
        lw t4, 1(t5)            // misaligned
        sw t6, 32(t5)
        lw t0, 0(t5)
        lw t1, 32(t5)
        bne t0, t6, fail
        bne t1, t6, fail
        j pass

        .data
        .align 5
area:   .fill 1200, 1, 0
