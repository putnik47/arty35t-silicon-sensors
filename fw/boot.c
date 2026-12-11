// UART boot loader, the only program in the bitstream (0x0000-0x0FFF of the BRAM).
// Prints "BOOT", then takes an application: 4-byte length (little-endian), the bytes, and a 4-byte sum of
// the bytes (mod 2^32). It stores the application at 0x1000, answers "RUN" and jumps there, or "BAD SUM"
// and waits for the next one. Host side: host/ss.py (load()).
#include "soc.h"

#define APP      0x1000u
#define APP_MAX  0x1E000u

int main(void)
{
    UART_DIV = 868;                        // 115200 baud at 100 MHz
    for (;;) {
        GPIO = 1;
        uart_puts("BOOT\r\n");
        uint32_t len = uart_get32();
        if (len == 0 || len > APP_MAX) { uart_puts("BAD LENGTH\r\n"); continue; }
        volatile uint8_t *dst = (volatile uint8_t *)APP;
        uint32_t sum = 0;
        for (uint32_t i = 0; i < len; i++) { uint8_t c = uart_getc_block(); dst[i] = c; sum += c; }
        if (uart_get32() != sum) { uart_puts("BAD SUM\r\n"); continue; }
        uart_puts("RUN\r\n");
        GPIO = 2;
        // the I-cache may hold old lines of 0x1000.. (not after a reset, but after a reload): flush it
        __asm__ volatile (".word 0x0000100F" ::: "memory");      // fence.i
        ((void (*)(void))APP)();
    }
}
