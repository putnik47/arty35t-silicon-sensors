# Firmware (riscv64-unknown-elf-gcc, RV32IM):
#   make boot.hex   UART boot loader, the BRAM init file of the bitstream (only after a change of boot.c)
#   make base.bin   base check (XADC), sent over UART by host/ss.py
#   make tdc.bin    TDC voltage sensor (host/tdc_check.py)
RV      = riscv64-unknown-elf-
CFLAGS  = -march=rv32im_zicsr -mabi=ilp32 -ffreestanding -nostdlib -Wall
WORDS   = 32768

all: boot.hex base.bin tdc.bin

boot.hex: crt0.S boot.c soc.h link_boot.ld
	$(RV)gcc $(CFLAGS) -Os -T link_boot.ld crt0.S boot.c -o boot.elf
	$(RV)objcopy -O binary -j .text -j .rodata boot.elf boot.bin
	$(RV)size boot.elf
	python3 bin2hex.py boot.bin boot.hex $(WORDS)

%.bin: crt0.S %.c soc.h link_app.ld
	$(RV)gcc $(CFLAGS) -O2 -T link_app.ld crt0.S $*.c -o $*.elf
	$(RV)objcopy -O binary $*.elf $@
	$(RV)size $*.elf

clean:
	rm -f *.elf *.bin *.hex

.PHONY: all clean
