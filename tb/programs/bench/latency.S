// Measures latencies on the core itself: a chain of N dependent operations,
// timed with mcycle, less the same thing with no operations. Each result is
// stored to `result`, which main in latency_main.c prints.
//
// Every function takes nothing and returns cycles in a0. The chain is run
// twice and only the second pass counts, so the caches are warm.

        .macro timed name, n, op1, op2=""
        .globl \name
        .align 5
\name:  li t6, 2
        la t0, chase_cell
        sw t0, 0(t0)
        sw t0, 4(t0)
        li t1, 7
        li t2, 3
1:      csrr t3, mcycle
        .rept \n
        \op1
        \op2
        .endr
        csrr t4, mcycle
        addi t6, t6, -1
        bnez t6, 1b
        sub a0, t4, t3
        ret
        .endm

        .text
        timed lat_empty,   0,  "nop"
        timed lat_alu,     64, "add t1, t1, t2"
        timed lat_alu_ind, 32, "add t1, t2, t2", "add t5, t2, t2"
        timed lat_mul,     64, "mul t1, t1, t2"
        timed lat_div,     8,  "divu t1, t1, t2"
        timed lat_load,    64, "lw t0, 0(t0)"
        timed lat_fwd,     32, "sw t0, 4(t0)", "lw t0, 4(t0)"

        .data
        .align 5
chase_cell: .word 0, 0, 0, 0
