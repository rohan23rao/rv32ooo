// Start-up for the C benchmarks: registers, stack, global pointer, cleared bss, main.
// The return value of main is the result: 0 passes.
        .section .text.init
        .globl _start
_start: .irp r,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
        li x\r, 0             // they start random in simulation
        .endr
        .option push
        .option norelax
        la gp, __global_pointer$
        .option pop
        la sp, _stack_top
        la t0, trap
        csrw mtvec, t0
        la t0, __bss_start
        la t1, __bss_end
1:      bgeu t0, t1, 2f
        sw zero, 0(t0)
        addi t0, t0, 4
        j 1b
2:      call main
        slli a0, a0, 1
        ori a0, a0, 1
        la t0, tohost
        sw a0, 0(t0)
3:      j 3b

        // nothing in a benchmark should trap
        .align 2
trap:   li a0, 0xbad1
        la t0, tohost
        sw a0, 0(t0)
        j trap

        .section .tohost,"aw",@progbits
        .align 6
        .globl tohost, console, roi
tohost:  .dword 0
console: .dword 0      // the harness prints every byte stored here
roi:     .dword 0      // 1 starts the measured region, 2 ends it
