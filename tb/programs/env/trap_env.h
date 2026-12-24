// Start-up and a trap handler that logs. Shared by the trap tests and the
// random programs.
//
// The handler appends mcause, mepc and mtval to a table and returns to the
// instruction after the one that trapped. It saves what it uses at a fixed
// address, since there is no mscratch, and needs sp for itself.
#ifndef TRAP_ENV_H
#define TRAP_ENV_H

        .section .text.init
        .globl _start
_start: .irp r,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
        li x\r, 0
        .endr
        la t0, trap_entry
        csrw mtvec, t0
        j main

        .align 2
trap_entry:
        sw t0, save_t0, sp
        sw t1, save_t1, sp
        lw t1, trap_ptr
        csrr t0, mcause
        sw t0, 0(t1)
        csrr t0, mepc
        sw t0, 4(t1)
        addi t0, t0, 4
        csrw mepc, t0
        csrr t0, mtval
        sw t0, 8(t1)
        addi t1, t1, 12
        // wrap the table after 256 entries
        la t0, trap_table + 12*256
        bne t1, t0, 1f
        la t1, trap_table
1:      sw t1, trap_ptr, sp
        lw t0, trap_count
        addi t0, t0, 1
        sw t0, trap_count, sp
        lw t0, save_t0
        lw t1, save_t1
        mret

pass:   li a0, 1
        j exit
fail:   slli a0, gp, 1
        ori a0, a0, 1
exit:   la t0, tohost
        sw a0, 0(t0)
        j exit

        .section .tohost,"aw",@progbits
        .align 6
        .globl tohost
tohost: .dword 0

        .data
        .align 3
save_t0:    .word 0
save_t1:    .word 0
trap_ptr:   .word trap_table
trap_count: .word 0
trap_table: .fill 3*256, 4, 0
        .text

// Expect the last trap to have been this one.
#define CHECK_TRAP(n, num, cause, tv)                      \
        li gp, num;                                        \
        lw t0, trap_count; li t1, n; bne t0, t1, fail;     \
        lw t2, trap_ptr;                                   \
        lw t0, -12(t2); li t1, cause; bne t0, t1, fail;    \
        lw t0, -4(t2); li t1, tv; bne t0, t1, fail;

#endif
