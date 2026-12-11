# Leakage assessment of the AES-256 core with the on-chip TDC: the TVLA fixed-vs-random test (Goodwill et al.,
# 2011; ISO/IEC 17825). Traces of encryptions of one fixed block and of random blocks are taken in random
# order under one key; Welch's t-test per sample tells whether the mean supply-voltage trace depends on the
# data. |t| > 4.5 at some sample = the data leaks into the sensor at that moment.
# Run from the repository root:  python host/aes_tvla.py [--n 2000] [--words 32] [--set 1|2]   (--replot: saved)
# The TVLA rule needs two independent sets (same key, own random data, own order): a sample counts as leaking only
# if |t| > 4.5 in both, with the same sign. --set 2 records the second set; with both saved, the plot shows both.
import argparse
import os
import struct
import sys

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import ss  # noqa: E402
from aes_trace import aes_trace  # noqa: E402

DATA = os.path.join(ss.ROOT, "data", "aes_tvla")
FIXED = bytes.fromhex("da39a3ee5e6b4b0d3255bfef95601890")    # the fixed block (any constant)


def welch(a, b):
    a, b = a.astype(float), b.astype(float)
    d = a.mean(0) - b.mean(0)
    se = np.sqrt(a.var(0, ddof=1) / len(a) + b.var(0, ddof=1) / len(b))
    # a sample can be constant in all traces (the edge always in the same tap): no difference, t = 0
    return np.divide(d, se, out=np.zeros_like(d), where=se > 0)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--replot", action="store_true", help="only analyse the saved traces")
    ap.add_argument("--port", default="COM4")
    ap.add_argument("--n", type=int, default=2000, help="traces per set")
    ap.add_argument("--words", type=int, default=32)       # 128 samples = 640 ns
    ap.add_argument("--set", type=int, default=1, choices=(1, 2))
    a = ap.parse_args()
    name = "tvla.npz" if a.set == 1 else "tvla2.npz"
    os.makedirs(DATA, exist_ok=True)
    if a.replot:
        return report()
    ss.program()
    b = ss.Board(a.port)
    try:
        b.load(os.path.join(ss.ROOT, "fw", "tdc.bin"))
        print(b.cmd("F").decode().splitlines()[0])
        print(b.cmd("C", struct.pack("<I", 64), timeout=120).decode().splitlines()[0])
        key = np.random.default_rng(2).bytes(32)    # one key for both sets (TVLA: fixed key)
        rng = np.random.default_rng(2)
        if a.set == 2:
            rng = np.random.default_rng(3)          # set 2: own random data and order
        else:
            rng.bytes(32)                           # set 1 as recorded: the key came first from this generator
        b.cmd("K", key)
        order = rng.permutation(np.r_[np.zeros(a.n, int), np.ones(a.n, int)])   # 0 fixed, 1 random
        fixed, rand = [], []
        for i, r in enumerate(order):
            if r:
                rand.append(aes_trace(b, a.words, rng.bytes(16))[1])
            else:
                fixed.append(aes_trace(b, a.words, FIXED)[1])
            if (i + 1) % 500 == 0:
                print(f"  {i + 1}/{len(order)} traces", flush=True)
    finally:
        b.close()
    fixed, rand = np.array(fixed), np.array(rand)
    np.savez(os.path.join(DATA, name), fixed=fixed, random=rand)
    report()


def load(name):
    p = os.path.join(DATA, name)
    if not os.path.exists(p):
        return None
    z = np.load(p)
    return z["fixed"], z["random"]


def report():
    sets = [x for x in (load("tvla.npz"), load("tvla2.npz")) if x is not None]
    ts = []
    for k, (fixed, rand) in enumerate(sets, 1):
        t = welch(fixed, rand)
        t0 = welch(rand[0::2], rand[1::2])          # control: two halves of the random set must not differ
        ns = np.arange(len(t)) * 5
        print(f"set {k}: {len(fixed)} fixed + {len(rand)} random traces of {len(t)} samples")
        print(f"  max |t| fixed vs random {np.abs(t).max():.1f} at {ns[np.abs(t).argmax()]} ns, "
              f"samples over 4.5: {(np.abs(t) > 4.5).sum()}")
        print(f"  max |t| random vs random {np.abs(t0).max():.1f} (control, should stay under 4.5)")
        ts.append((t, t0))
    ns = np.arange(len(ts[0][0])) * 5
    if len(ts) == 2:
        (t1, _), (t2, _) = ts
        both = (np.abs(t1) > 4.5) & (np.abs(t2) > 4.5) & (np.sign(t1) == np.sign(t2))
        print(f"leaking in both sets, same sign: {both.sum()} samples at "
              + ", ".join(f"{x}" for x in ns[both]) + " ns")
        print(f"correlation of the two t curves: {np.corrcoef(t1, t2)[0, 1]:.2f}")
    for i in range(0, len(ns), 16):
        print(f"  {i * 5:4d} ns " + " ".join(f"{v:+6.1f}" for v in ts[-1][0][i:i + 16]))

    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt
    fig, ax = plt.subplots(figsize=(9, 3.8))
    ax.axvspan(85, 225, color="tab:orange", alpha=0.15, label="AES-256, 14 rounds")
    ax.plot(ns, ts[0][1], lw=1, color="gray", label="random vs random (control)")
    for k, (t, _) in enumerate(ts, 1):
        ax.plot(ns, t, lw=1.4 if k == 1 else 1.1, marker="o", ms=2,
                label=f"fixed vs random, set {k}" if len(ts) == 2 else "fixed vs random")
    if len(ts) == 2:
        ax.plot(ns[both], ts[0][0][both], "x", color="tab:red", ms=6, label="over 4.5 in both sets")
    for y in (4.5, -4.5):
        ax.axhline(y, color="tab:red", lw=0.8, ls="--")
    n = sum(len(f) + len(r) for f, r in sets)
    ax.set_xlabel("time after the trigger, ns")
    ax.set_ylabel("Welch t")
    ax.set_title(f"TVLA of AES-256 with an on-chip TDC, {len(sets)} set(s), {n} traces (|t| > 4.5 = leakage)")
    ax.legend(loc="upper right", fontsize=8)
    ax.grid(alpha=0.3)
    fig.tight_layout()
    fig.savefig(os.path.join(DATA, "aes_tvla.png"), dpi=150)
    print("plot: data/aes_tvla/aes_tvla.png")


if __name__ == "__main__":
    main()
