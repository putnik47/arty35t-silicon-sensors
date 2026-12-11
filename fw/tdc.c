// TDC voltage sensor (rtl/tdc.v) over UART. Commands (numbers are 4-byte little-endian):
//   'P' n    move the capture phase by n steps (signed, 17.9 ps each); answers "PHASE p"
//   'S'      sweep: for each of 300 phase steps (one 5 ns period and a bit) the mean count of 256 samples;
//            answers "SWEEP" and 300 lines "phase mean*16"
//   'C' t    calibrate: move the phase until both edges are inside the chain and the mean count is near t;
//            answers "PHASE p MEAN m*16 EVEN e*16 ODD o*16"
//   'T' n    trace of n words (4n samples at 200 MHz); answers "TRACE n" and 4n raw bytes
//   'R'      raw taps of the first sample of the last trace, "RAW" + 32 hex digits (tap 127 first)
//   'H' c a b  heater: c = group enables (bits 3:0) | always on (bit 4), window from sample a to b
//   'X'      XADC line (temperature, VCCINT, ...)
//   'K' 32 bytes   AES-256 key (FIPS 197 byte order)
//   'A' n 16 bytes trace of n words around one AES-256 encryption of the block; answers "AES" + the
//                  ciphertext in hex, "TRACE n" and 4n raw bytes
//   'B' n 16 bytes the same as 'A', but a dummy start: same trigger and CPU activity, the core stays idle
//                  (reference trace; the ciphertext printed is the previous one)
//   'Q' n u m s    trace of n words around one run of a post-quantum unit: u = 'k' Keccak-f[1600] or 'n' the
//                  ML-DSA forward NTT, m = 0 run or 1 dummy start, s = 4-byte seed of the input (xorshift32, see
//                  pqc_load); answers "TRACE n" and 4n raw bytes
//   'V' u s  run the unit on the input of seed s without a trace; answers "OUT" and the output words in hex
//            (50 state words or 256 coefficients), for the check against the Python reference
//   'F'      AES-256 known-answer test (FIPS 197 C.3), "AES KAT PASS" or "AES KAT FAIL"
#include "soc.h"

#define TDC(o)     REG(0x84000000u + (o))
#define TDC_TRACE  ((volatile uint32_t *)0x84010000u)

#define AES(o)     REG(0x85000000u + (o))
#define PQC(o)     REG(0x86000000u + (o))

// input of the post-quantum units from a 32-bit seed: Keccak gets 50 state words, the NTT 256 coefficients
// (each word mod q), both straight from xorshift32 (Marsaglia), seed 0 taken as 1
static uint32_t xs;
static uint32_t xorshift(void) { xs ^= xs << 13; xs ^= xs >> 17; xs ^= xs << 5; return xs; }
static void pqc_load(int unit, uint32_t seed)
{
    xs = seed ? seed : 1;
    if (unit == 'k') for (int i = 0; i < 50; i++)  PQC(4 * i) = xorshift();
    else             for (int i = 0; i < 256; i++) PQC(0x400 + 4 * i) = xorshift() % 8380417u;
}
static void pqc_run(int unit, int dummy)
{
    PQC(0x1000) = (unit == 'k' ? 1u : 2u) | (dummy ? 4u : 0u);     // NTT: operation 0
    while (PQC(0x1000) & 1) ;
}

static void aes_key(const uint8_t *k)
{
    for (int i = 0; i < 8; i++)
        AES(4 * i) = ((uint32_t)k[4*i] << 24) | ((uint32_t)k[4*i+1] << 16) | ((uint32_t)k[4*i+2] << 8) | k[4*i+3];
}
static void aes_run(const uint8_t *p, uint8_t *c, uint32_t start)
{
    for (int i = 0; i < 4; i++)
        AES(0x20 + 4 * i) = ((uint32_t)p[4*i] << 24) | ((uint32_t)p[4*i+1] << 16) | ((uint32_t)p[4*i+2] << 8) | p[4*i+3];
    AES(0x30) = start;                           // 1 = encrypt, 3 = dummy (no encryption)
    while (AES(0x50) & 1) ;
    for (int i = 0; i < 4; i++) {
        uint32_t w = AES(0x40 + 4 * i);
        c[4*i] = w >> 24; c[4*i+1] = w >> 16; c[4*i+2] = w >> 8; c[4*i+3] = w;
    }
}

static int32_t phase(void) { return (int16_t)(TDC(0x04) & 0xFFFF); }

static void step(int up)
{
    while (TDC(0x04) & 0x80000000u) ;
    TDC(0x04) = up ? 1 : 2;
    while (TDC(0x04) & 0x80000000u) ;
}

static void trace(uint32_t n)
{
    TDC(0x00) = n;
    for (volatile int i = 0; i < 20; i++) ;          // the start reaches the 200 MHz domain
    while (TDC(0x00) & 1) ;
}

static uint32_t mean16(uint32_t words)              // mean count of 4*words samples, times 16
{
    trace(words);
    uint32_t s = 0;
    for (uint32_t i = 0; i < words; i++) {
        uint32_t w = TDC_TRACE[i];
        s += (w & 255) + ((w >> 8) & 255) + ((w >> 16) & 255) + (w >> 24);
    }
    return (s * 4u) / words;                          // 16 * s / (4 * words)
}

// mean counts of the even and the odd samples (rising and falling edges of the launch FF), times 16
static void mean_eo(uint32_t words, uint32_t *e, uint32_t *o)
{
    trace(words);
    uint32_t se = 0, so = 0;
    for (uint32_t i = 0; i < words; i++) {
        uint32_t w = TDC_TRACE[i];
        se += (w & 255) + ((w >> 16) & 255);
        so += ((w >> 8) & 255) + (w >> 24);
    }
    *e = (se * 8u) / words;                           // 16 * se / (2 * words)
    *o = (so * 8u) / words;
}

static void xadc_line(void)
{
    uart_puts("XADC temp ");  putfix(xadc_temp_tenths(XADC(0)), 1);
    uart_puts(" C, VCCINT "); putdec(xadc_mv(XADC(1)));
    uart_puts(" mV, min ");   putdec(xadc_mv(XADC(5)));
    uart_puts(" max ");       putdec(xadc_mv(XADC(4)));
    uart_puts(" mV\r\n");
}

int main(void)
{
    uart_puts("TDC sensor on Arty A7-35T, ID "); puthex(REG(0x8FF00000u), 8); uart_puts("\r\n");
    for (;;) {
        uart_puts("READY\r\n");
        uint8_t cmd = uart_getc_block();
        GPIO = 4;
        if (cmd == 'P') {
            int32_t n = (int32_t)uart_get32();
            for (; n > 0; n--) step(1);
            for (; n < 0; n++) step(0);
            uart_puts("PHASE "); putfix(phase(), 0); uart_puts("\r\n");
        } else if (cmd == 'S') {
            uart_puts("SWEEP\r\n");
            for (int i = 0; i < 300; i++) {
                uint32_t m = mean16(64);
                putfix(phase(), 0); uart_putc(' '); putdec(m); uart_puts("\r\n");
                step(1);
            }
        } else if (cmd == 'C') {
            // The two edges sit at different places in the chain, so the mean count of all samples can hit the
            // target with one edge saturated (128) and the other at the start of the chain. Walk the phase up
            // (the count grows with it, and wraps after one period) until both edges are well inside the
            // chain (16..112 taps) and their mean is within 2 taps of the target.
            uint32_t t = uart_get32() * 16u, e, o;
            mean_eo(64, &e, &o);
            for (int i = 0; i < 600; i++) {
                uint32_t m = (e + o) / 2;
                if (e >= 256 && e <= 1792 && o >= 256 && o <= 1792 && m + 32 >= t && m <= t + 32) break;
                step(1);
                mean_eo(64, &e, &o);
            }
            uart_puts("PHASE "); putfix(phase(), 0); uart_puts(" MEAN "); putdec((e + o) / 2);
            uart_puts(" EVEN "); putdec(e); uart_puts(" ODD "); putdec(o); uart_puts("\r\n");
        } else if (cmd == 'T') {
            uint32_t n = uart_get32();
            if (n == 0 || n > 4096) { uart_puts("ERROR: length\r\n"); continue; }
            trace(n);
            uart_puts("TRACE "); putdec(n); uart_puts("\r\n");
            for (uint32_t i = 0; i < n; i++) {
                uint32_t w = TDC_TRACE[i];
                for (int k = 0; k < 4; k++) uart_putc((char)(w >> (8 * k)));
            }
        } else if (cmd == 'R') {
            uart_puts("RAW ");
            for (int i = 3; i >= 0; i--) puthex(TDC(0x20 + 4 * i), 8);
            uart_puts("\r\n");
        } else if (cmd == 'H') {
            uint32_t c = uart_get32(), a = uart_get32(), b = uart_get32();
            TDC(0x0C) = a; TDC(0x10) = b; TDC(0x08) = c;
            uart_puts("HEATER\r\n");
        } else if (cmd == 'K') {
            uint8_t k[32];
            for (int i = 0; i < 32; i++) k[i] = uart_getc_block();
            aes_key(k);
            uart_puts("KEY\r\n");
        } else if (cmd == 'A' || cmd == 'B') {
            uint32_t n = uart_get32();
            uint8_t p[16], c[16];
            for (int i = 0; i < 16; i++) p[i] = uart_getc_block();
            if (n == 0 || n > 4096) { uart_puts("ERROR: length\r\n"); continue; }
            TDC(0x14) = n;                               // arm; the AES start triggers the trace
            aes_run(p, c, cmd == 'A' ? 1 : 3);
            while (TDC(0x00) & 3) ;
            uart_puts("AES ");
            for (int i = 0; i < 16; i++) puthex(c[i], 2);
            uart_puts("\r\nTRACE "); putdec(n); uart_puts("\r\n");
            for (uint32_t i = 0; i < n; i++) {
                uint32_t w = TDC_TRACE[i];
                for (int k = 0; k < 4; k++) uart_putc((char)(w >> (8 * k)));
            }
        } else if (cmd == 'Q') {
            uint32_t n = uart_get32();
            int u = uart_getc_block(), m = uart_getc_block();
            uint32_t seed = uart_get32();
            if (n == 0 || n > 4096 || (u != 'k' && u != 'n')) { uart_puts("ERROR: arguments\r\n"); continue; }
            pqc_load(u, seed);
            for (volatile int i = 0; i < 200; i++) ;     // let the supply settle after the data-dependent load
            TDC(0x14) = n;                               // arm; the unit's start triggers the trace
            pqc_run(u, m);
            while (TDC(0x00) & 3) ;
            uart_puts("TRACE "); putdec(n); uart_puts("\r\n");
            for (uint32_t i = 0; i < n; i++) {
                uint32_t w = TDC_TRACE[i];
                for (int k = 0; k < 4; k++) uart_putc((char)(w >> (8 * k)));
            }
        } else if (cmd == 'V') {
            int u = uart_getc_block();
            uint32_t seed = uart_get32();
            if (u != 'k' && u != 'n') { uart_puts("ERROR: unit\r\n"); continue; }
            pqc_load(u, seed);
            pqc_run(u, 0);
            uart_puts("OUT");
            for (int i = 0; i < (u == 'k' ? 50 : 256); i++) {
                uart_putc(' ');
                puthex(PQC(u == 'k' ? 4 * i : 0x400 + 4 * i), 8);
            }
            uart_puts("\r\n");
        } else if (cmd == 'F') {
            static const uint8_t k[32] = {0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,
                                          24,25,26,27,28,29,30,31};
            static const uint8_t p[16] = {0x00,0x11,0x22,0x33,0x44,0x55,0x66,0x77,0x88,0x99,0xaa,0xbb,0xcc,0xdd,0xee,0xff};
            static const uint8_t e[16] = {0x8e,0xa2,0xb7,0xca,0x51,0x67,0x45,0xbf,0xea,0xfc,0x49,0x90,0x4b,0x49,0x60,0x89};
            uint8_t c[16];
            aes_key(k); aes_run(p, c, 1);
            int ok = 1;
            for (int i = 0; i < 16; i++) ok &= c[i] == e[i];
            uart_puts(ok ? "AES KAT PASS\r\n" : "AES KAT FAIL\r\n");
        } else if (cmd == 'X') xadc_line();
        else uart_puts("ERROR: unknown command\r\n");
        GPIO = 2;
    }
}
