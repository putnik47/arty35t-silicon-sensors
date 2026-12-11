// Base check of the SoC: XADC readings over UART.
//   'X'  one line: temperature, VCCINT, VCCAUX, VCCBRAM, VCCINT min/max since configuration, DRP reads
//   'H'  heat: the CPU spins for the 4-byte number of milliseconds (little-endian), then answers "DONE"
#include "soc.h"

static void xadc_line(void)
{
    uart_puts("XADC temp ");      putfix(xadc_temp_tenths(XADC(0)), 1);
    uart_puts(" C, VCCINT ");     putdec(xadc_mv(XADC(1)));
    uart_puts(" mV, VCCAUX ");    putdec(xadc_mv(XADC(2)));
    uart_puts(" mV, VCCBRAM ");   putdec(xadc_mv(XADC(3)));
    uart_puts(" mV, VCCINT min "); putdec(xadc_mv(XADC(5)));
    uart_puts(" max ");           putdec(xadc_mv(XADC(4)));
    uart_puts(" mV, reads ");     putdec(XADC(6));
    uart_puts(", retries ");     putdec(XADC(7));
    uart_puts("\r\n");
}

int main(void)
{
    uart_puts("silicon sensors base on Arty A7-35T, ID "); puthex(REG(0x8FF00000u), 8); uart_puts("\r\n");
    for (;;) {
        uart_puts("READY\r\n");
        uint8_t cmd = uart_getc_block();
        GPIO = 4;
        if (cmd == 'X') xadc_line();
        else if (cmd == 'H') {
            uint32_t ms = uart_get32(), t0 = CYCLES;
            while ((uint32_t)(CYCLES - t0) < ms * 100000u) ;
            uart_puts("DONE\r\n");
        }
        else uart_puts("ERROR: unknown command\r\n");
        GPIO = 2;
    }
}
