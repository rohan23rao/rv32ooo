OUTPUT_ARCH("riscv")
ENTRY(_start)
SECTIONS
{
  . = 0x80000000;
  .text.init : { *(.text.init) }
  .text : { *(.text .text.*) }
  . = ALIGN(64);
  .tohost : { *(.tohost) }
  . = ALIGN(64);
  .data : { *(.rodata .rodata.* .srodata .srodata.*) *(.data .data.*)
            . = ALIGN(8); __global_pointer$ = . + 0x800; *(.sdata .sdata.*) }
  .bss : { __bss_start = .; *(.sbss .sbss.* .bss .bss.* COMMON); . = ALIGN(8); __bss_end = .; }
  . = ALIGN(64);
  _end = .;
  . = . + 0x10000;
  _stack_top = .;
}
