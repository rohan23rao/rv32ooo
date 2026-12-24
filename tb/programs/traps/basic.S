// ecall, ebreak, illegal instructions: cause and tval, and execution goes on
// after the trapping instruction.
#include "trap_env.h"
main:
        ecall
        CHECK_TRAP(1, 1, 11, 0)
b1:     ebreak
        li gp, 2
        lw t2, trap_ptr
        lw t0, -4(t2)
        la t1, b1
        bne t0, t1, fail
        .word 0xffffffff
        CHECK_TRAP(3, 3, 2, 0xffffffff)
        .word 0x00000000
        CHECK_TRAP(4, 4, 2, 0)
        csrr a0, 0x7c0                  // no such csr
        CHECK_TRAP(5, 5, 2, 0x7c002573)
        .word 0x0000300f                // reserved in misc-mem
        CHECK_TRAP(6, 6, 2, 0x0000300f)
        .word 0x02001013                // slli with a bad funct7
        CHECK_TRAP(7, 7, 2, 0x02001013)
        // fence is fine
        fence
        CHECK_TRAP(7, 8, 2, 0x02001013)
        // back to back
        li gp, 9
        ecall
        ecall
        .word 0xffffffff
        ecall
        lw t0, trap_count
        li t1, 11
        bne t0, t1, fail
        j pass
