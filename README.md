# arty35t-silicon-sensors

Analog measurements with plain FPGA logic on the **Arty A7-35T** (Artix-7 XC7A35T): an on-chip
**time-to-digital converter (TDC) used as a supply-voltage sensor**, fast enough to see a single AES-256
core switching on the same die. (A ring-oscillator PUF comes next.)

The whole setup is one FPGA: a VexRiscv CPU runs the experiments, an AES-256 core is the device under test,
and the sensor is a 128-tap carry chain a few slices away from it. No oscilloscope, no shunt resistor, no
probes: the sensor is ordinary logic, which is exactly why remote power side channels on shared FPGAs
(cloud FPGAs, multi-tenant SoCs) are a concern.

![AES-256 seen from the on-chip TDC](data/aes_trace/aes_mean_trace.png)

*Top: mean sensor traces around an AES start and around a dummy start (same trigger, same CPU activity,
the core stays idle). Bottom: their difference, the AES alone. The count drops by up to 3.3 taps during the
14 rounds (85–225 ns after the trigger), standard error 0.02 taps.*

## Results (on the board)

| What | Result |
|---|---|
| Sensor resolution | about 21 ps per tap (0.85 taps per 17.9 ps MMCM phase step), 128 taps ≈ 2.7 ns |
| Noise of one sample | 0.3–0.6 taps (200 MS/s, 5 ns per sample) |
| Heater (4 × 512 toggling FFs at 200 MHz) | count 62.2 → 56.7 taps during the heater, overshoot to 63.3 after it; the XADC VCCINT reading stayed at 943–948 mV |
| AES-256, one encryption (14 cycles at 100 MHz) | a dip of 1.2–3.3 taps for 140 ns, 500 + 500 traces |
| TVLA fixed vs random, two independent sets of 2000 + 2000 traces | max \|t\| = 73.2 and 101.0 (threshold 4.5), both at 115 ns; 20 samples over the threshold in both sets with the same sign; the two t curves correlate at 0.91; controls random vs random: max \|t\| = 2.9 and 2.6 |

![TDC phase sweep and heater test](data/tdc_check/tdc_check.png)

*Left: the capture clock phase swept over one 5 ns period, the transition walking through the chain.
Rising and falling edges run at different speeds, hence the step at about 4 ns. Right: the heater
switched on from 20 to 60 µs. The supply sags, recovers slowly while the heater is still on (the regulator
catches up), and overshoots when the load goes away.*

![TVLA of AES-256 with the on-chip TDC](data/aes_tvla/aes_tvla.png)

*Test Vector Leakage Assessment (fixed vs random plaintext, Welch's t-test per sample), two independent sets
under the same key, each with its own random data and order. A sample counts as leaking only if |t| > 4.5 in
both sets with the same sign (red crosses): 12 samples during the AES rounds (95–230 ns), as expected for a
core without masking. The crosses after 560 ns are most likely the CPU reading and printing the ciphertext
(a fixed plaintext also gives a fixed ciphertext on the bus); this has not been checked separately.*

This repository does leakage *assessment* only: it shows that the data reaches the sensor, it does not
recover keys.

## How the sensor works

```
 clk_s 200 MHz ──► launch FF (toggles) ─► 8 × LUT1 ─► CARRY4 × 32 (128 taps) ─┐
                                          (delay)    one column, fixed LOC    │
 clk_c 200 MHz, fine phase shift ─────────────────────────────────► 128 FFs ◄─┘
 (MMCM, 17.9 ps steps)                                                │
                                                     count = number of taps the edge passed
                                                                      │
                                           trace RAM 4096 × 32 (4 samples per word) ─► CPU
```

Each clock period the launch flip-flop toggles and its edge runs down the carry chain; the capture
flip-flops, clocked by a phase-shifted copy of the same clock, take a snapshot. The number of taps the
edge passed (a thermometer code, converted with a popcount) is the delay of the chain in that cycle.
Logic delay grows when the core supply sags, so a lower count means a lower VCCINT at the sensor.

Details:

- **Placement is fixed** (`constraints/tdc_place.tcl`): the launch FF, the LUT delay line and the
  32 CARRY4 with their capture FFs sit in one column, `SLICE_X36Y51..Y91`. The launch → capture path is a
  false path; the two 200 MHz clocks are asynchronous to the 100 MHz CPU clock.
- **Calibration**: the CPU shifts the capture phase (MMCM dynamic phase shift) until the mean count is in
  the middle of the chain (`C 64`).
- **Even and odd samples**: the launch FF toggles, so rising and falling edges alternate. They run at
  different speeds through the chain (about ±8 taps), so the analysis compares the same sample index or
  gives even and odd samples their own level, and averages pairs (10 ns per point).
- **Trigger**: the AES wrapper pulses a trigger to the TDC 8 CPU cycles before it starts the core; an
  armed TDC (register `0x14`) starts its trace on it. Crossing into the 200 MHz domain adds about 3 cycles.
- **Heater**: 4 groups of 512 flip-flops toggling at 200 MHz in a programmable sample window, to check the
  sensor with a known load.

## The device under test

`rtl/aes_victim.v` wraps the AES-256 core of [putnik47/mldsa-fpga](https://github.com/putnik47/mldsa-fpga)
(`aes/aes_core.sv`, one round per cycle, 14 cycles per block; a git submodule). The CPU writes key and
plaintext, starts the core (`1`), or makes a dummy start (`3`): same trigger and the same 14 busy cycles,
but the core stays idle. The dummy start gives the reference traces above. The firmware checks the core
against the FIPS 197 C.3 test vector before every run.

## Memory map

| Address | What |
|---|---|
| `0x0000_0000` | BRAM 128 KB: `0x0000` boot loader (4 KB, loads a program over UART), `0x1000` program |
| `0x8200_0000` | GPIO (LEDs), `+4` UART divider, `+8` UART data (115200), `+C` cycle counter |
| `0x8300_0000` | XADC monitor: temperature, VCCINT, VCCAUX, VCCBRAM, VCCINT max/min, read count |
| `0x8400_0000` | TDC: control, phase shift, heater, trigger arm; `+0x10000` trace RAM |
| `0x8500_0000` | AES-256 under test: key, plaintext, start, ciphertext, busy |
| `0x8FF0_0000` | ID `0x5353_0001` |

## Resources and timing

Board build (Vivado 2024.2), whole design: **5 829 LUT, 5 243 FF, 41 BRAM tiles, 4 DSP, 1 MMCM, XADC;
WNS +0.228 ns**. Of that:

| Block | LUT | FF |
|---|---|---|
| CPU (VexRiscv) and its bus, 128 KB BRAM | 2 208 | 1 541 |
| TDC with heater and trace RAM (4 BRAM tiles) | 2 381 | 2 788 |
| AES-256 core with its wrapper | 1 206 | 795 |
| XADC monitor | 33 | 113 |

## Layout

```
rtl/          ss_top (top, devices), ss_core (CPU, BRAM, GPIO, UART), tdc, aes_victim, xadc_mon, simpleuart
constraints/  arty.xdc (pins), tdc_place.tcl (sensor placement, clock groups)
fw/           boot loader, base (XADC), tdc (sensor and AES commands); RV32IM, bare metal
host/         ss.py (programs the board, loads firmware, sends commands), tdc_check.py, aes_trace.py, aes_tvla.py
data/         recorded traces (.npy/.npz) and the plots above
third_party/  VexRiscv (MIT), mldsa-fpga (submodule, MIT)
```

## Build and run

You need Vivado 2024.2 (WebPACK is enough), `riscv64-unknown-elf-gcc` (run in WSL here), and Python 3
with `pyserial numpy matplotlib`. The board is on `COM4` by default (`--port`).

```sh
git submodule update --init
make -C fw                                         # boot.hex, base.bin, tdc.bin
vivado -mode batch -source build.tcl               # build/ss_top.bit, reports/

python host/ss.py fw/base.bin X                    # program, load, print the XADC line
python host/tdc_check.py                           # phase sweep, calibration, heater test
python host/aes_trace.py                           # AES vs dummy traces (about 5 min)
python host/aes_tvla.py                            # TVLA set 1, 4000 traces (about 15 min)
python host/aes_tvla.py --set 2                    # TVLA set 2, the same key, own data and order
```

The analysis scripts (`tdc_check.py`, `aes_trace.py`, `aes_tvla.py`) with `--replot` redraw the plots from the saved data, without a board.

## Limitations

- One board, one placement, room temperature. The tap size and the response to the heater differ from die
  to die and with the sensor location.
- The count is not calibrated in millivolts: the XADC (about 1 MS/s, one channel at a time) is far too slow to give a reference
  on this time scale.
- The sensor and the AES core sit close to each other; how far the leak reaches across the die has not
  been measured yet.

## References

- M. Zhao, G. E. Suh, *FPGA-Based Remote Power Side-Channel Attacks*, IEEE S&P 2018 (ring-oscillator
  sensor).
- F. Schellenberg, D. R. E. Gnad, A. Moradi, M. B. Tahoori, *An Inside Job: Remote Power Analysis Attacks
  on FPGAs*, DATE 2018 (TDC sensor).
- G. Goodwill, B. Jun, J. Jaffe, P. Rohatgi, *A testing methodology for side-channel resistance validation*,
  NIST NIAT 2011 (TVLA); ISO/IEC 17825.
