// Precise state around a trap that is found late, early, or on the wrong
// path.
#include "trap_env.h"
main:   la s0, buf
        li s2, 1000
        li s3, 7
        // younger work finishes long before the trap reaches the head
        li gp, 1
        li a1, 1
        li a2, 2
        li a3, 3
        div a0, s2, s3
        rem a0, a0, s3
        lw a4, 1(a0)                    // misaligned, waits for the divides
        addi a1, a1, 10
        addi a2, a2, 10
        sw a1, 0(s0)
        lw a3, 0(s0)
        li t1, 11
        bne a1, t1, fail
        bne a3, t1, fail
        // two exceptions, the younger one is found first
        li gp, 2
        lw t0, trap_count
        div a0, s2, s3
        lw a4, 1(a0)                    // a0 = 142, misaligned
        ecall
        lw t1, trap_count
        addi t0, t0, 2
        bne t0, t1, fail
        lw t2, trap_ptr
        lw t0, -24(t2)
        li t1, 4
        bne t0, t1, fail
        lw t0, -12(t2)
        li t1, 11
        bne t0, t1, fail
        // exceptions in the shadow of a mispredicted branch do not happen
        li gp, 3
        lw s4, trap_count
        li s5, 20
1:      div a0, s2, s3
        andi a0, a0, 1                  // 142: even, taken
        beqz a0, 2f
        ecall
        .word 0xffffffff
        lw a4, 1(s0)
        sw a4, 0(s0)
        jalr zero, 2(s0)
2:      addi s5, s5, -1
        bnez s5, 1b
        lw t0, trap_count
        bne t0, s4, fail
        lw t0, 0(s0)
        li t1, 11
        bne t0, t1, fail
        // a store older than the trap is there, the younger one happens once
        li gp, 4
        li t0, 5
        sw t0, 4(s0)
        ecall
        lw t0, 4(s0)
        addi t0, t0, 1
        sw t0, 4(s0)
        lw t0, 4(s0)
        li t1, 6
        bne t0, t1, fail
        j pass
        .data
        .align 5
buf:    .word 0, 0, 0, 0
        .text
