/* Application: loaded over UART by the boot loader (boot.c) to 0x1000 and started with a jump.
   0x1000-0x1EFFF program and data, 0x1F000-0x1FFFF stack (4 KB, grows down from 0x20000). */
OUTPUT_ARCH(riscv)
ENTRY(_start)
MEMORY { RAM (rwx) : ORIGIN = 0x00001000, LENGTH = 0x1E000 }
SECTIONS
{
    .text : { *(.text.start) *(.text*) } > RAM
    .rodata : { *(.rodata*) *(.srodata*) } > RAM
    .data : { *(.data*) *(.sdata*) } > RAM
    .bss (NOLOAD) : { _bss_start = .; *(.bss*) *(.sbss*) *(COMMON) _bss_end = .; } > RAM
    _end = .;
    /DISCARD/ : { *(.comment) *(.riscv.attributes) *(.eh_frame*) }
}
