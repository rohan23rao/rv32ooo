// Every csr, every access form, and the counters.
#include "trap_env.h"
main:   li gp, 1
        // mepc drops the low bits
        li t0, 0x12345677
        csrw mepc, t0
        csrr t1, mepc
        li t2, 0x12345674
        bne t1, t2, fail
        li gp, 2
        li t0, 0xa5a5a5a5
        csrw mtval, t0
        csrrw t1, mtval, zero
        bne t0, t1, fail
        csrr t1, mtval
        bnez t1, fail
        li gp, 3
        csrwi mtval, 21
        csrrsi t0, mtval, 10
        li t1, 21
        bne t0, t1, fail
        csrrci t0, mtval, 3
        li t1, 31
        bne t0, t1, fail
        csrrc t0, mtval, t1
        li t1, 28
        bne t0, t1, fail
        csrrs t0, mtval, zero           // reads only
        bnez t0, fail
        li gp, 4
        csrwi mcause, 9
        csrr t0, mcause
        li t1, 9
        bne t0, t1, fail
        // interrupt enable stack in mstatus
        li gp, 5
        csrsi mstatus, 8
        ecall
        csrr t0, mstatus
        andi t0, t0, 0x88
        li t1, 0x88
        bne t0, t1, fail
        csrci mstatus, 8
        ecall
        csrr t0, mstatus
        andi t0, t0, 0x88
        li t1, 0x80
        bne t0, t1, fail
        // instructions retired between two reads
        li gp, 6
        csrr t0, minstret
        nop
        nop
        csrr t1, minstret
        sub t1, t1, t0
        li t2, 3
        bne t1, t2, fail
        csrr t0, minstreth
        bnez t0, fail
        // the cycle counter moves
        li gp, 7
        csrr t0, mcycle
        csrr t1, mcycle
        bgeu t0, t1, fail
        csrr t0, mcycleh
        bnez t0, fail
        csrr t0, mhpmcounter3
        csrr t0, mhpmcounter4
        csrr t0, mhpmcounter5
        li t0, 100
        csrw minstret, t0
        csrr t1, minstret
        bne t0, t1, fail
        // a csr read right behind the instructions it depends on, and one in
        // the shadow of a branch
        li gp, 8
        li a0, 5
        mul a0, a0, a0
        csrw mtval, a0
        beqz a0, 1f
        csrr a1, mtval
        bne a0, a1, fail
        j pass
1:      csrwi mtval, 0
        j fail
