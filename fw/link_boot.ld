/* UART boot loader (boot.c), the BRAM init file of the bitstream: 0x0000-0x0FFF. Its variables are on the
   stack, so loading an application to 0x1000 cannot overwrite them. */
OUTPUT_ARCH(riscv)
ENTRY(_start)
MEMORY { ROM (rx) : ORIGIN = 0x00000000, LENGTH = 0x1000 }
SECTIONS
{
    .text : { *(.text.start) *(.text*) } > ROM
    .rodata : { *(.rodata*) *(.srodata*) } > ROM
    .data : { *(.data*) *(.sdata*) } > ROM
    .bss (NOLOAD) : { _bss_start = .; *(.bss*) *(.sbss*) *(COMMON) _bss_end = .; } > ROM
    ASSERT(SIZEOF(.data) == 0 && SIZEOF(.bss) == 0, "boot loader must not have variables outside the stack")
    /DISCARD/ : { *(.comment) *(.riscv.attributes) *(.eh_frame*) }
}
