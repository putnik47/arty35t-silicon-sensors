# First check of the TDC voltage sensor (rtl/tdc.v, fw/tdc.c) on the board:
#   1. phase sweep: the mean count over one period of the capture phase (the edge walking through the chain)
#   2. calibration to the middle of the chain, the raw taps of one sample
#   3. traces with the heater off and with all 4 groups switched on from sample 4000 to 12000:
#      the count must drop while the heater runs (lower VCCINT, slower logic)
# Run from the repository root:  python host/tdc_check.py [--port COM4] [--no-program]   (--replot: saved data)
import argparse
import os
import struct
import sys

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import ss  # noqa: E402

DATA = os.path.join(ss.ROOT, "data", "tdc_check")


def trace(b, words):
    out = b.cmd("T", struct.pack("<I", words), until=b"TRACE %d\r\n" % words)
    raw = b.read_exact(4 * words, timeout=10 + words / 2000)
    b.read_until(b"READY\r\n")
    return np.frombuffer(raw, dtype=np.uint8).astype(int)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--replot", action="store_true", help="only plot the saved data")
    ap.add_argument("--port", default="COM4")
    ap.add_argument("--no-program", action="store_true")
    ap.add_argument("--traces", type=int, default=20)
    a = ap.parse_args()
    os.makedirs(DATA, exist_ok=True)
    if a.replot:
        return plot()
    if not a.no_program:
        ss.program()
    b = ss.Board(a.port)
    try:
        print(b.load(os.path.join(ss.ROOT, "fw", "tdc.bin")).strip().splitlines()[-2])
        print(b.cmd("X").decode().splitlines()[0])

        out = b.cmd("S", timeout=120).decode()
        sweep = np.array([[int(x) for x in l.split()] for l in out.splitlines() if l and l[0] in "-0123456789"])
        np.savetxt(os.path.join(DATA, "sweep.txt"), sweep, fmt="%d", header="phase_steps mean_count_x16")
        m = sweep[:, 1] / 16
        print(f"sweep: {len(sweep)} phase steps, mean count from {m.min():.1f} to {m.max():.1f}")
        print("  " + " ".join(f"{x:.0f}" for x in m[::10]))

        print(b.cmd("C", struct.pack("<I", 64), timeout=120).decode().splitlines()[0])
        trace(b, 1)
        print(b.cmd("R").decode().splitlines()[0])

        words = 4096                                      # 16384 samples = 82 us
        b.cmd("H", struct.pack("<III", 0x0, 0, 0))
        off = np.array([trace(b, words) for _ in range(a.traces)])
        b.cmd("H", struct.pack("<III", 0xF, 4000, 12000))
        on = np.array([trace(b, words) for _ in range(a.traces)])
        b.cmd("H", struct.pack("<III", 0x0, 0, 0))
        np.save(os.path.join(DATA, "heater_off.npy"), off)
        np.save(os.path.join(DATA, "heater_on.npy"), on)

        mo, mn = off.mean(0), on.mean(0)
        seg = lambda x, i, j: x[:, i:j].mean()
        print(f"heater off: mean {off.mean():.2f}, std of one sample {off.std(0).mean():.2f}")
        print(f"heater on:  before {seg(on, 1000, 3900):.2f}, during {seg(on, 5000, 11500):.2f}, "
              f"after {seg(on, 13000, 16000):.2f}")
        print("mean count per 1024 samples, heater off:", " ".join(f"{x:.1f}" for x in mo.reshape(-1, 1024).mean(1)))
        print("mean count per 1024 samples, heater on: ", " ".join(f"{x:.1f}" for x in mn.reshape(-1, 1024).mean(1)))
        print(b.cmd("X").decode().splitlines()[0])
    finally:
        b.close()
    plot()


def plot():
    """the phase sweep (the transfer curve of the sensor) and the heater test, as data/tdc_check/tdc_check.png"""
    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt
    sweep = np.loadtxt(os.path.join(DATA, "sweep.txt"), dtype=int)
    off = np.load(os.path.join(DATA, "heater_off.npy")).astype(float)
    on = np.load(os.path.join(DATA, "heater_on.npy")).astype(float)
    fig, (ax1, ax2) = plt.subplots(1, 2, figsize=(11, 3.8), gridspec_kw={"width_ratios": [1, 1.6]})
    ax1.plot(sweep[:, 0] * 17.857, sweep[:, 1] / 16, lw=1.4)
    ax1.set_xlabel("capture clock phase, ps (17.9 ps per MMCM step)")
    ax1.set_ylabel("mean count (taps of 128)")
    ax1.set_title("phase sweep: the edge walks through the chain")
    ax1.grid(alpha=0.3)
    k = 128                                             # 128 samples = 640 ns per point
    t = (np.arange(off.shape[1] // k) + 0.5) * k * 5e-3
    for x, name, c in ((off, "heater off", "gray"), (on, "heater on (4 x 512 FFs)", "tab:blue")):
        ax2.plot(t, x.mean(0).reshape(-1, k).mean(1), lw=1.4, color=c, label=name)
    ax2.axvspan(4000 * 5e-3, 12000 * 5e-3, color="tab:red", alpha=0.1, label="heater window")
    ax2.set_xlabel("time, us")
    ax2.set_ylabel("mean count (taps)")
    ax2.set_title(f"heater test, means of {len(on)} traces")
    ax2.legend(loc="lower right", fontsize=8)
    ax2.grid(alpha=0.3)
    fig.tight_layout()
    fig.savefig(os.path.join(DATA, "tdc_check.png"), dpi=150)
    print("plot: data/tdc_check/tdc_check.png")


if __name__ == "__main__":
    main()
