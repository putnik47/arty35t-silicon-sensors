// SoC registers (rtl/ss_core.v, rtl/ss_top.v) and UART helpers. IO addresses have bit 31 set (uncached).
#pragma once
#include <stdint.h>

#define REG(a)    (*(volatile uint32_t *)(a))
#define GPIO      REG(0x82000000u)
#define UART_DIV  REG(0x82000004u)
#define UART_DAT  REG(0x82000008u)
#define CYCLES    REG(0x8200000Cu)
#define XADC(i)   REG(0x83000000u + 4u * (i))   // 0 temp, 1 VCCINT, 2 VCCAUX, 3 VCCBRAM, 4 VCCINT max, 5 min, 6 reads

static inline void uart_putc(char c) { UART_DAT = (uint8_t)c; }   // the bus waits while a byte is sent
static inline void uart_puts(const char *s) { while (*s) uart_putc(*s++); }
static inline int uart_getc(void)                                  // -1 if no byte has arrived
{
    uint32_t v = UART_DAT;
    return v == 0xFFFFFFFFu ? -1 : (int)(v & 0xFF);
}
static inline uint8_t uart_getc_block(void)
{
    int c;
    while ((c = uart_getc()) < 0) ;
    return (uint8_t)c;
}
static inline uint32_t uart_get32(void)                            // little-endian
{
    uint32_t v = 0;
    for (int i = 0; i < 4; i++) v |= (uint32_t)uart_getc_block() << (8 * i);
    return v;
}
static inline void putdec(uint32_t v)
{
    char b[12];
    int n = 0;
    do { b[n++] = '0' + v % 10; v /= 10; } while (v);
    while (n) uart_putc(b[--n]);
}
static inline void puthex(uint32_t v, int digits)
{
    for (int i = digits - 1; i >= 0; i--) uart_putc("0123456789abcdef"[(v >> (4 * i)) & 15]);
}
static inline void putfix(int32_t v, int decimals)                 // v / 10^decimals, e.g. putfix(453, 1) -> 45.3
{
    if (v < 0) { uart_putc('-'); v = -v; }
    uint32_t p = 1;
    for (int i = 0; i < decimals; i++) p *= 10;
    putdec((uint32_t)v / p);
    if (decimals) {
        uart_putc('.');
        uint32_t f = (uint32_t)v % p;
        for (uint32_t q = p / 10; q; q /= 10) { uart_putc('0' + f / q); f %= q; }
    }
}
// XADC codes: temperature in tenths of a degree C, supply voltages in millivolts (UG480)
static inline int32_t xadc_temp_tenths(uint32_t code)
{
    int32_t c = (int32_t)((code * 100795u + 4096u) / 8192u) - 27315;    // hundredths
    return (c >= 0 ? c + 5 : c - 5) / 10;
}
static inline uint32_t xadc_mv(uint32_t code) { return (code * 3000u + 2048u) / 4096u; }
