// Misaligned loads, stores and jump targets. Nothing is written by the
// instruction that traps.
#include "trap_env.h"
main:   la s0, buf
        li s1, 0x5a5a5a5a
        mv a0, s1
        lw a0, 1(s0)
        lh a0, 1(s0)
        lhu a0, 3(s0)
        lw a0, 2(s0)
        li gp, 1
        bne a0, s1, fail
        lw t0, trap_count
        li t1, 4
        bne t0, t1, fail
        lw t2, trap_ptr
        la t1, buf + 2
        lw t0, -4(t2)
        bne t0, t1, fail
        lw t0, -12(t2)
        li t1, 4
        bne t0, t1, fail
        // these are aligned
        lb a1, 1(s0)
        lh a1, 2(s0)
        lbu a1, 3(s0)
        // stores
        sw s1, 1(s0)
        sh s1, 3(s0)
        li gp, 2
        lw t2, trap_ptr
        lw t0, -12(t2)
        li t1, 6
        bne t0, t1, fail
        lw t0, 0(s0)
        li t1, 0x03020100
        bne t0, t1, fail
        lw t0, 4(s0)
        li t1, 0x07060504
        bne t0, t1, fail
        // jumps: the link register keeps its value
        li gp, 3
        li ra, 77
        la t0, good + 2
        jalr ra, t0, 0
        li t1, 77
        bne ra, t1, fail
        lw t2, trap_ptr
        lw t0, -12(t2)
        bnez t0, fail
        lw t0, -4(t2)
        la t1, good + 2
        bne t0, t1, fail
        li gp, 4
        .word 0x002000ef                // jal ra, . + 2
        li t1, 77
        bne ra, t1, fail
        lw t0, trap_count
        li t1, 8
        bne t0, t1, fail
        // branch to a misaligned target: only if it is taken
        li gp, 5
        .word 0x00001163                // bne x0, x0, . + 2
        lw t0, trap_count
        bne t0, t1, fail
        .word 0x00000163                // beq x0, x0, . + 2
        lw t0, trap_count
        li t1, 9
        bne t0, t1, fail
        // jalr clears bit 0 before it checks
        li gp, 6
        la t0, good + 1
        jalr ra, t0, 0
        j fail
good:   lw t0, trap_count
        li t1, 9
        bne t0, t1, fail
        j pass
        .data
        .align 4
buf:    .word 0x03020100, 0x07060504
        .text
