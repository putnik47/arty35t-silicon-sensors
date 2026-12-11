# arty35t-silicon-sensors

Analog measurements with plain FPGA logic on the **Arty A7-35T** (Artix-7 XC7A35T): an on-chip
**time-to-digital converter (TDC) used as a supply-voltage sensor**, fast enough to see a single AES-256
encryption, the 24 rounds of Keccak-f[1600] and the 8 layers of an ML-DSA NTT on the same die.
(A ring-oscillator PUF comes next.)

The whole setup is one FPGA: a VexRiscv CPU runs the experiments, AES-256, Keccak-f[1600] and an ML-DSA
NTT unit are the devices under test, and the sensor is a 128-tap carry chain a few slices away from it. No oscilloscope, no shunt resistor, no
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
| AES TVLA fixed vs random, two independent sets of 2000 + 2000 traces | max \|t\| = 73.2 and 101.0 (threshold 4.5), both at 115 ns; 20 samples over the threshold in both sets with the same sign; the two t curves correlate at 0.91; controls random vs random: max \|t\| = 2.9 and 2.6 |
| Keccak-f[1600], one permutation (24 cycles at 100 MHz) | a dip of 3–10 taps for 240 ns, then an overshoot to +6 taps and a ringing of about 200 ns period; 500 + 500 traces, standard error 0.03 taps |
| Keccak TVLA, two sets of 2000 + 2000 | max \|t\| = 41.3 and 50.3 at 265 ns; 36 samples over 4.5 in both sets with the same sign, none before the permutation starts; correlation 0.99; controls 1.5 and 2.5 |
| ML-DSA NTT, 256 coefficients (1 065 cycles, 10.6 µs) | all 8 layers visible (a short rise at each layer boundary, where the butterfly pipeline drains); the mean dip grows from 0.8 to 2.0 taps over the 8 layers; 200 + 200 traces |
| NTT TVLA, two sets of 1000 + 1000 | max \|t\| = 12.3 and 11.0, both at 2.3 µs; 154 samples over 4.5 in both sets with the same sign, 153 of them inside the NTT, none before it; correlation 0.85; controls 2.8 and 2.6 |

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

## Keccak and the ML-DSA NTT

The same sensor, with Keccak-f[1600] and the NTT unit of [putnik47/mldsa-fpga](https://github.com/putnik47/mldsa-fpga)
as the devices under test (`rtl/pqc_victim.v`). Inputs come from a 32-bit seed (xorshift32 on the board);
before every run the host checks both units against Python references (a Keccak-f checked against
hashlib SHA3-256 and SHAKE128, the ML-DSA reference NTT) on five seeds.

![Keccak-f[1600] seen from the on-chip TDC](data/pqc/k_spa.png)

*Run minus dummy start for Keccak-f[1600]. The dip starts 90 ns after the trigger and lasts 24 cycles
(shaded). When the core stops, the supply overshoots by 6 taps and rings for several hundred ns.*

![ML-DSA NTT seen from the on-chip TDC](data/pqc/n_spa.png)

*Run minus dummy start for the NTT (Cooley-Tukey, 8 layers of 128 butterflies, dotted lines at the layer
boundaries). At each boundary the butterfly pipeline drains for 5 cycles, and the load briefly drops. The dip
grows from layer to layer while the switching activity stays the same, so this is most likely the slow
response of the supply, which also recovers only over several µs after the NTT. The fine comb of spikes
continues after the NTT ends, so it does not come from the NTT (see below).*

**Where the comb comes from.** While the unit runs, the CPU polls its busy bit (`lw`, `andi`, `bnez`), then
the busy bit of the TDC. One loop iteration takes 10 cycles, and the loop starts with the same write that
triggers the trace, so its supply ripple is locked to the trigger: the mean traces of runs and of dummy
starts each repeat every 100 ns (autocorrelation 1.000), and the pattern is the same in both. It does not
cancel in the difference because the sensor is not linear. The odd samples only take the values 53–56, and
53 is a wide bin (64 k hits against 19 k for 54, none at 52). At the dip of the CPU ripple both run and dummy
start sit at 53, and their difference shrinks from about −1.5 to −0.1 taps, once per loop iteration. One
`nop` added to the polling loops moved the period of both the ripple and the comb from 100 to 110 ns.

![TVLA of Keccak-f[1600]](data/pqc/k_tvla.png)

*Keccak TVLA (fixed vs random state). The leaking samples sit inside the permutation and in the overshoot
right after it.*

![TVLA of the ML-DSA NTT](data/pqc/n_tvla.png)

*NTT TVLA (fixed vs random polynomial). Weaker than Keccak (max |t| about 12), but present through all
8 layers; after the NTT the t curves fall to the level of the control.*

**Loading the input leaks too.** In the first Keccak TVLA the firmware wrote the 50 state words and started
the core right away. Then 8 samples *before* the permutation (0–80 ns) and single samples at 620–920 ns
leaked in both sets (|t| up to 21). The state input is a register that feeds the Keccak logic directly, so
writing it switches data-dependent logic, and the supply rings for a few hundred ns after that. With a
pause of a few µs between loading and start (now in the firmware), the samples before the start and the
late ones are gone (the table above shows this run). The NTT input goes into block RAM; its TVLA, taken
before the pause was added, had no leaking sample before the start either.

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
- **Calibration**: the CPU shifts the capture phase (MMCM dynamic phase shift) until both the rising-edge
  and the falling-edge samples are inside the chain (16–112 taps) and the mean count is near the middle
  (`C 64`). Asking only for the mean is not enough: after the Keccak/NTT rebuild it found a phase where one
  edge was saturated at 128 taps and the other one was near 0, and the signal was 8 times weaker.
- **Even and odd samples**: the launch FF toggles, so rising and falling edges alternate. They run at
  different speeds through the chain (about ±8 taps), so the analysis compares the same sample index or
  gives even and odd samples their own level, and averages pairs (10 ns per point).
- **Trigger**: the AES wrapper (and the Keccak/NTT wrapper) pulses a trigger to the TDC 8 CPU cycles before it starts the core; an
  armed TDC (register `0x14`) starts its trace on it. Crossing into the 200 MHz domain adds about 3 cycles.
- **Heater**: 4 groups of 512 flip-flops toggling at 200 MHz in a programmable sample window, to check the
  sensor with a known load.

## The device under test

`rtl/aes_victim.v` wraps the AES-256 core of [putnik47/mldsa-fpga](https://github.com/putnik47/mldsa-fpga)
(`aes/aes_core.sv`, one round per cycle, 14 cycles per block; a git submodule). The CPU writes key and
plaintext, starts the core (`1`), or makes a dummy start (`3`): same trigger and the same 14 busy cycles,
but the core stays idle. The dummy start gives the reference traces above. The firmware checks the core
against the FIPS 197 C.3 test vector before every run.

`rtl/pqc_victim.v` holds Keccak-f[1600] (`keccak/keccak_f1600.sv`, one round per cycle) and the polynomial
unit (`ntt/poly_arith.sv`, operation 0 = forward NTT mod q = 8 380 417) of the same repository. The CPU writes
the 1600-bit state or the 256 coefficients, then starts one unit, or makes a dummy start with the same
trigger and the same busy time (24 or 1 064 cycles).

## Memory map

| Address | What |
|---|---|
| `0x0000_0000` | BRAM 128 KB: `0x0000` boot loader (4 KB, loads a program over UART), `0x1000` program |
| `0x8200_0000` | GPIO (LEDs), `+4` UART divider, `+8` UART data (115200), `+C` cycle counter |
| `0x8300_0000` | XADC monitor: temperature, VCCINT, VCCAUX, VCCBRAM, VCCINT max/min, read count |
| `0x8400_0000` | TDC: control, phase shift, heater, trigger arm; `+0x10000` trace RAM |
| `0x8500_0000` | AES-256 under test: key, plaintext, start, ciphertext, busy |
| `0x8600_0000` | Keccak and NTT under test: `+0x000` Keccak state (50 words), `+0x400` / `+0x800` polynomial RAM A / B, `+0x1000` start (bit 0 Keccak, bit 1 NTT, bit 2 dummy) and busy |
| `0x8FF0_0000` | ID `0x5353_0001` |

## Resources and timing

Board build (Vivado 2024.2), whole design: **11 020 LUT, 8 709 FF, 44.5 BRAM tiles, 6 DSP, 1 MMCM, XADC;
WNS +0.441 ns**. Of that:

| Block | LUT | FF |
|---|---|---|
| CPU (VexRiscv) and its bus, 128 KB BRAM | 2 409 | 1 544 |
| TDC with heater and trace RAM (4 BRAM tiles) | 2 381 | 2 788 |
| AES-256 core with its wrapper | 1 204 | 795 |
| Keccak-f[1600] and NTT with their wrapper | 4 983 | 3 463 |
| of that Keccak-f[1600] | 4 167 | 1 619 |
| of that NTT unit (`poly_arith`, 2 BRAM, 2 DSP) | 734 | 219 |
| XADC monitor | 42 | 113 |

The AES results above were recorded with the earlier build without Keccak and NTT (5 829 LUT,
WNS +0.228 ns); they have not been repeated with this one.

## Layout

```
rtl/          ss_top (top, devices), ss_core (CPU, BRAM, GPIO, UART), tdc, aes_victim, pqc_victim, xadc_mon, simpleuart
constraints/  arty.xdc (pins), tdc_place.tcl (sensor placement, clock groups)
fw/           boot loader, base (XADC), tdc (sensor, AES, Keccak and NTT commands); RV32IM, bare metal
host/         ss.py (programs the board, loads firmware, sends commands), tdc_check.py, aes_trace.py, aes_tvla.py,
              pqc_trace.py (Keccak and NTT: check, run vs dummy, TVLA)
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
python host/pqc_trace.py check                     # Keccak and NTT against the Python references
python host/pqc_trace.py spa --unit k              # Keccak run vs dummy (--unit n: the NTT)
python host/pqc_trace.py tvla --unit k --set 1     # TVLA set 1 (then --set 2); --unit n for the NTT
```

The analysis scripts (`tdc_check.py`, `aes_trace.py`, `aes_tvla.py`, `pqc_trace.py`) with `--replot` redraw the plots from the saved data, without a board.

## Limitations

- One board, one placement, room temperature. The tap size and the response to the heater differ from die
  to die and with the sensor location.
- The count is not calibrated in millivolts: the XADC (about 1 MS/s, one channel at a time) is far too slow to give a reference
  on this time scale.
- The sensor and the units under test sit close to each other; how far the leak reaches across the die has not
  been measured yet.
- The sensor is not linear: the taps of a carry chain have uneven widths, and near a wide bin a voltage
  change gives no change in the count. Amplitudes in the run-minus-dummy plots therefore vary with what else
  moves the supply at that moment (the CPU polling loop, see the NTT comb). TVLA compares each sample with
  itself and is not affected; sweeping the capture phase over several bins would average this out.
- Open question: the AES samples after 560 ns have not been traced to their source.

## References

- M. Zhao, G. E. Suh, *FPGA-Based Remote Power Side-Channel Attacks*, IEEE S&P 2018 (ring-oscillator
  sensor).
- F. Schellenberg, D. R. E. Gnad, A. Moradi, M. B. Tahoori, *An Inside Job: Remote Power Analysis Attacks
  on FPGAs*, DATE 2018 (TDC sensor).
- G. Goodwill, B. Jun, J. Jaffe, P. Rohatgi, *A testing methodology for side-channel resistance validation*,
  NIST NIAT 2011 (TVLA); ISO/IEC 17825.
