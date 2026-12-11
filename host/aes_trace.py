# The AES-256 core under the TDC: known-answer test, then traces of many encryptions of random blocks (each
# trace starts 8 CPU cycles before the core), interleaved with reference traces of dummy starts (same trigger
# and CPU activity, the core stays idle). The difference of the means is the AES alone; saved with a plot.
# Run from the repository root:  python host/aes_trace.py [--n 500] [--words 32]
import argparse
import os
import struct
import sys

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import ss  # noqa: E402

DATA = os.path.join(ss.ROOT, "data", "aes_trace")


def aes_trace(b, words, block, dummy=False):
    b.sp.write((b"B" if dummy else b"A") + struct.pack("<I", words) + block)
    head = b.read_until(b"TRACE %d\r\n" % words)
    ct = bytes.fromhex(head.split(b"AES ")[1][:32].decode())
    raw = b.read_exact(4 * words)
    b.read_until(b"READY\r\n")
    return ct, np.frombuffer(raw, dtype=np.uint8).astype(np.int16)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--replot", action="store_true", help="only analyse the saved traces")
    ap.add_argument("--port", default="COM4")
    ap.add_argument("--n", type=int, default=500)
    ap.add_argument("--words", type=int, default=32)       # 128 samples = 640 ns
    a = ap.parse_args()
    os.makedirs(DATA, exist_ok=True)
    if a.replot:
        return report(np.load(os.path.join(DATA, "traces.npy")), np.load(os.path.join(DATA, "dummy.npy")))
    ss.program()
    b = ss.Board(a.port)
    try:
        b.load(os.path.join(ss.ROOT, "fw", "tdc.bin"))
        print(b.cmd("F").decode().splitlines()[0])
        print(b.cmd("C", struct.pack("<I", 64), timeout=120).decode().splitlines()[0])
        rng = np.random.default_rng(1)
        b.cmd("K", rng.bytes(32))
        traces, dummy = [], []
        for _ in range(a.n):                              # interleaved, so that slow drift hits both alike
            traces.append(aes_trace(b, a.words, rng.bytes(16))[1])
            dummy.append(aes_trace(b, a.words, rng.bytes(16), dummy=True)[1])
        traces, dummy = np.array(traces), np.array(dummy)
    finally:
        b.close()
    np.save(os.path.join(DATA, "traces.npy"), traces)
    np.save(os.path.join(DATA, "dummy.npy"), dummy)
    report(traces, dummy)


def pairs(x):
    return (x[..., 0::2] + x[..., 1::2]) / 2


def report(traces, dummy):
    """rising and falling edges of the TDC run at different speeds, so even and odd samples have their own
    level: the means are compared sample by sample and then pairs are averaged (10 ns per point)"""
    ma, md = traces.astype(float).mean(0), dummy.astype(float).mean(0)
    lvl = np.array([md[0::2].mean(), md[1::2].mean()])[np.arange(len(md)) % 2]
    pa, pd = pairs(ma - lvl), pairs(md - lvl)
    diff = pairs(ma - md)
    se = np.sqrt(pairs(traces.astype(float)).var(0) / len(traces) + pairs(dummy.astype(float)).var(0) / len(dummy))
    print(f"{len(traces)} AES + {len(dummy)} dummy traces of {len(ma)} samples (5 ns each), "
          f"noise of one sample {traces.std(0).mean():.2f}, standard error of the difference {se.mean():.2f}")
    for name, x in (("AES  ", pa), ("dummy", pd), ("diff ", diff)):
        print(name)
        for i in range(0, len(x), 16):
            print(f"  {i * 10:4d} ns " + " ".join(f"{v:+5.2f}" for v in x[i:i + 16]))

    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt
    t = np.arange(len(diff)) * 10
    fig, (ax1, ax2) = plt.subplots(2, 1, figsize=(9, 6), sharex=True)
    for ax in (ax1, ax2):
        ax.axvspan(85, 225, color="tab:orange", alpha=0.15)
        ax.axhline(0, color="gray", lw=0.8)
        ax.grid(alpha=0.3)
    ax1.plot(t, pa, lw=1.4, marker="o", ms=2.5, label="AES start")
    ax1.plot(t, pd, lw=1.4, marker="o", ms=2.5, color="gray", label="dummy start (no AES)")
    ax1.set_ylabel("TDC count - mean (taps)")
    ax1.set_title(f"AES-256 seen from an on-chip TDC on the same FPGA, means of {len(traces)} + {len(dummy)} traces")
    ax1.legend(loc="lower right")
    ax2.fill_between(t, diff - 3 * se, diff + 3 * se, color="tab:blue", alpha=0.2, label="+/-3 standard errors")
    ax2.plot(t, diff, lw=1.4, marker="o", ms=2.5, label="AES - dummy")
    ax2.text(155, 0.3, "AES-256, 14 rounds", ha="center", color="tab:orange")
    ax2.set_xlabel("time after the trigger, ns")
    ax2.set_ylabel("difference (taps)")
    ax2.legend(loc="lower right")
    fig.tight_layout()
    fig.savefig(os.path.join(DATA, "aes_mean_trace.png"), dpi=150)
    print("plot: data/aes_trace/aes_mean_trace.png")


if __name__ == "__main__":
    main()
