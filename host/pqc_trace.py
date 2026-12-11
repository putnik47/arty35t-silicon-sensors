# The ML-DSA building blocks of mldsa-fpga under the on-chip TDC: Keccak-f[1600] (SHAKE / SHA3) and the
# forward NTT of the polynomial unit.
#   check  the outputs of both units against Python references (FIPS 202 permutation below, FIPS 204 NTT from
#          third_party/mldsa-fpga/ntt/mldsa_ref.py), on the input the board makes from a seed
#   spa    traces of runs interleaved with dummy starts (same trigger, same CPU activity, the unit idle); the
#          difference of the means shows the unit alone: 24 Keccak rounds, 8 NTT layers
#   tvla   fixed vs random input (Welch's t-test per sample), two independent sets (--set 1|2)
# Run from the repository root:
#   python host/pqc_trace.py spa  --unit k|n [--n 500]
#   python host/pqc_trace.py tvla --unit k|n [--n 2000] [--set 1|2]
#   add --replot to any of them to analyse the saved traces only
import argparse
import os
import struct
import sys

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import ss  # noqa: E402
from aes_tvla import welch  # noqa: E402

sys.path.insert(0, os.path.join(ss.ROOT, "third_party", "mldsa-fpga", "ntt"))
import mldsa_ref  # noqa: E402

DATA = os.path.join(ss.ROOT, "data", "pqc")
Q = 8380417
FIXED_SEED = 0x2545F491
UNITS = {                       # words of trace (4 samples of 5 ns each), the unit's window after the trigger, ns
    "k": dict(name="Keccak-f[1600]", words=48, start=85, length=240),
    "n": dict(name="ML-DSA NTT", words=750, start=85, length=10640),
}


# ---------------- references ----------------
def xorshift_words(seed, n):
    x, out = seed or 1, []
    for _ in range(n):
        x ^= (x << 13) & 0xFFFFFFFF
        x ^= x >> 17
        x ^= (x << 5) & 0xFFFFFFFF
        out.append(x)
    return out


RC = [0x0000000000000001, 0x0000000000008082, 0x800000000000808A, 0x8000000080008000, 0x000000000000808B,
      0x0000000080000001, 0x8000000080008081, 0x8000000000008009, 0x000000000000008A, 0x0000000000000088,
      0x0000000080008009, 0x000000008000000A, 0x000000008000808B, 0x800000000000008B, 0x8000000000008089,
      0x8000000000008003, 0x8000000000008002, 0x8000000000000080, 0x000000000000800A, 0x800000008000000A,
      0x8000000080008081, 0x8000000000008080, 0x0000000080000001, 0x8000000080008008]
ROT = [[0, 36, 3, 41, 18], [1, 44, 10, 45, 2], [62, 6, 43, 15, 61], [28, 55, 25, 21, 56], [27, 20, 39, 8, 14]]


def keccak_f(lanes):
    """FIPS 202 Keccak-f[1600] on 25 lanes, lane (x, y) at index x + 5y"""
    M = (1 << 64) - 1
    rot = lambda v, n: ((v << n) | (v >> (64 - n))) & M if n else v
    a = [[lanes[x + 5 * y] for y in range(5)] for x in range(5)]
    for rc in RC:
        c = [a[x][0] ^ a[x][1] ^ a[x][2] ^ a[x][3] ^ a[x][4] for x in range(5)]
        d = [c[(x - 1) % 5] ^ rot(c[(x + 1) % 5], 1) for x in range(5)]
        a = [[a[x][y] ^ d[x] for y in range(5)] for x in range(5)]
        b = [[0] * 5 for _ in range(5)]
        for x in range(5):
            for y in range(5):
                b[y][(2 * x + 3 * y) % 5] = rot(a[x][y], ROT[x][y])
        a = [[b[x][y] ^ (~b[(x + 1) % 5][y] & b[(x + 2) % 5][y]) for y in range(5)] for x in range(5)]
        a[0][0] ^= rc
    return [a[i % 5][i // 5] for i in range(25)]


def reference(unit, seed):
    if unit == "k":
        w = xorshift_words(seed, 50)
        lanes = [w[2 * i] | (w[2 * i + 1] << 32) for i in range(25)]
        out = keccak_f(lanes)
        return [v for lane in out for v in (lane & 0xFFFFFFFF, lane >> 32)]
    return mldsa_ref.ntt([x % Q for x in xorshift_words(seed, 256)])


def check(b):
    rng = np.random.default_rng(7)
    ok = True
    for unit in "kn":
        for seed in [1, FIXED_SEED] + [int(x) for x in rng.integers(1, 2**32, 3)]:
            out = b.cmd("V", unit.encode() + struct.pack("<I", seed), until=b"READY\r\n", timeout=10).decode()
            got = [int(x, 16) for x in out.split("OUT")[1].split("\r\n")[0].split()]
            good = got == reference(unit, seed)
            ok &= good
            print(f"  {UNITS[unit]['name']:15s} seed {seed:08x}: {'PASS' if good else 'FAIL'}")
    print("REFERENCE CHECK " + ("PASS" if ok else "FAIL"))
    return ok


# ---------------- traces ----------------
def trace(b, unit, words, seed, dummy=False):
    b.sp.write(b"Q" + struct.pack("<I", words) + unit.encode() + bytes([dummy]) + struct.pack("<I", seed))
    b.read_until(b"TRACE %d\r\n" % words, timeout=30)
    raw = b.read_exact(4 * words, timeout=30)
    b.read_until(b"READY\r\n")
    return np.frombuffer(raw, dtype=np.uint8).astype(np.int16)


def board():
    ss.program()
    b = ss.Board(PORT)
    b.load(os.path.join(ss.ROOT, "fw", "tdc.bin"))
    print(b.cmd("F").decode().splitlines()[0])
    if not check(b):
        b.close()
        sys.exit("the units do not match the references, no traces taken")
    print(b.cmd("C", struct.pack("<I", 64), timeout=120).decode().splitlines()[0])
    return b


def run_spa(a, u, path):
    b = board()
    rng = np.random.default_rng(11)
    runs, dummies = [], []
    try:
        for i in range(a.n):                              # interleaved, so that slow drift hits both alike
            runs.append(trace(b, a.unit, u["words"], int(rng.integers(1, 2**32))))
            dummies.append(trace(b, a.unit, u["words"], int(rng.integers(1, 2**32)), dummy=True))
            if (i + 1) % 100 == 0:
                print(f"  {2 * (i + 1)}/{2 * a.n} traces", flush=True)
    finally:
        b.close()
    np.savez_compressed(path, run=np.array(runs), dummy=np.array(dummies))


def run_tvla(a, u, path):
    b = board()
    rng = np.random.default_rng(20 + a.set)               # own random data and order per set
    order = rng.permutation(np.r_[np.zeros(a.n, int), np.ones(a.n, int)])
    fixed, rand = [], []
    try:
        for i, r in enumerate(order):
            if r:
                rand.append(trace(b, a.unit, u["words"], int(rng.integers(1, 2**32))))
            else:
                fixed.append(trace(b, a.unit, u["words"], FIXED_SEED))
            if (i + 1) % 500 == 0:
                print(f"  {i + 1}/{len(order)} traces", flush=True)
    finally:
        b.close()
    np.savez_compressed(path, fixed=np.array(fixed), random=np.array(rand))


# ---------------- analysis ----------------
def pairs(x):
    return (x[..., 0::2] + x[..., 1::2]) / 2


def plot_setup():
    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt
    return plt


def window(ax, u, unit):
    """the unit's window; the NTT is drawn in us, with its 8 layers of 128 butterflies + 5 cycles of drain"""
    sc = 1000 if unit == "n" else 1
    ax.axvspan(u["start"] / sc, (u["start"] + u["length"]) / sc, color="tab:orange", alpha=0.12)
    if unit == "n":
        for k in range(1, 8):
            ax.axvline((u["start"] + 1330 * k) / sc, color="tab:orange", lw=0.6, ls=":")


def report_spa(unit, path):
    u = UNITS[unit]
    z = np.load(path)
    run, dummy = z["run"].astype(float), z["dummy"].astype(float)
    diff = pairs(run.mean(0) - dummy.mean(0))
    se = np.sqrt(pairs(run).var(0) / len(run) + pairs(dummy).var(0) / len(dummy))
    t = np.arange(len(diff)) * 10
    inside = (t >= u["start"]) & (t < u["start"] + u["length"])
    print(f"{u['name']}: {len(run)} runs + {len(dummy)} dummy starts of {run.shape[1]} samples, "
          f"standard error of the difference {se.mean():.3f} taps")
    print(f"  before the unit: mean difference {diff[t < u['start']].mean():+.3f}, "
          f"max |difference| {np.abs(diff[t < u['start']]).max():.2f}")
    print(f"  in the window:   mean difference {diff[inside].mean():+.3f}, min {diff[inside].min():+.2f}")
    if unit == "n":
        for k in range(8):
            s = (t >= u["start"] + 1330 * k) & (t < u["start"] + 1330 * (k + 1))
            print(f"  layer {k} (len {128 >> k:3d}): mean difference {diff[s].mean():+.3f}")
    else:
        print("  per 10 ns from 60 ns: " + " ".join(f"{v:+.2f}" for v in diff[6:40]))

    plt = plot_setup()
    fig, ax = plt.subplots(figsize=(10 if unit == "n" else 9, 3.6))
    window(ax, u, unit)
    x, y = (t / 1000, diff) if unit == "n" else (t, diff)
    ax.fill_between(x, y - 3 * se, y + 3 * se, color="tab:blue", alpha=0.2, label="+/-3 standard errors")
    ax.plot(x, y, lw=0.8 if unit == "n" else 1.4, marker=None if unit == "n" else "o", ms=2.5,
            label="run - dummy start")
    if unit == "n":
        k = 8                                          # 80 ns running mean on top of the 10 ns points
        ax.plot(x[k - 1:], np.convolve(y, np.ones(k) / k, "valid"), lw=1.6, color="tab:red", label="80 ns mean")
    ax.axhline(0, color="gray", lw=0.8)
    ax.set_xlabel("time after the trigger, " + ("us" if unit == "n" else "ns"))
    ax.set_ylabel("TDC count difference (taps)")
    what = "8 layers of 128 butterflies (dotted: layer boundaries)" if unit == "n" else "24 rounds"
    ax.set_title(f"{u['name']} seen from an on-chip TDC, {what}; {len(run)} + {len(dummy)} traces")
    ax.legend(loc="lower right", fontsize=8)
    ax.grid(alpha=0.3)
    fig.tight_layout()
    png = path.replace(".npz", ".png")
    fig.savefig(png, dpi=150)
    print("plot: " + os.path.relpath(png, ss.ROOT))


def report_tvla(unit):
    u = UNITS[unit]
    sets = []
    for k in (1, 2):
        p = os.path.join(DATA, f"{unit}_tvla{k}.npz")
        if os.path.exists(p):
            z = np.load(p)
            sets.append((z["fixed"], z["random"]))
    ts = []
    for k, (f, r) in enumerate(sets, 1):
        t, t0 = welch(f, r), welch(r[0::2], r[1::2])
        ns = np.arange(len(t)) * 5
        print(f"{u['name']} set {k}: {len(f)} fixed + {len(r)} random traces of {len(t)} samples")
        print(f"  max |t| fixed vs random {np.abs(t).max():.1f} at {ns[np.abs(t).argmax()]} ns, "
              f"samples over 4.5: {(np.abs(t) > 4.5).sum()}")
        print(f"  max |t| random vs random {np.abs(t0).max():.1f} (control, should stay under 4.5)")
        ts.append((t, t0))
    ns = np.arange(len(ts[0][0])) * 5
    both = None
    if len(ts) == 2:
        (t1, _), (t2, _) = ts
        both = (np.abs(t1) > 4.5) & (np.abs(t2) > 4.5) & (np.sign(t1) == np.sign(t2))
        inside = (ns >= u["start"]) & (ns < u["start"] + u["length"])
        print(f"leaking in both sets, same sign: {both.sum()} samples, {(both & inside).sum()} of them in the "
              f"unit's window, {(both & (ns < u['start'])).sum()} before it")
        print(f"correlation of the two t curves: {np.corrcoef(t1, t2)[0, 1]:.2f}")

    plt = plot_setup()
    fig, ax = plt.subplots(figsize=(10 if unit == "n" else 9, 3.8))
    window(ax, u, unit)
    x = ns / (1000 if unit == "n" else 1)
    ax.plot(x, ts[0][1], lw=0.8, color="gray", label="random vs random (control)")
    for k, (t, _) in enumerate(ts, 1):
        ax.plot(x, t, lw=1.0 if unit == "n" else 1.4, label=f"fixed vs random, set {k}")
    if both is not None:
        ax.plot(x[both], ts[0][0][both], "x", color="tab:red", ms=4, label="over 4.5 in both sets")
    for y in (4.5, -4.5):
        ax.axhline(y, color="tab:red", lw=0.8, ls="--")
    n = sum(len(f) + len(r) for f, r in sets)
    ax.set_xlabel("time after the trigger, " + ("us" if unit == "n" else "ns"))
    ax.set_ylabel("Welch t")
    ax.set_title(f"TVLA of {u['name']} with an on-chip TDC, {len(sets)} set(s), {n} traces")
    ax.legend(loc="upper right", fontsize=8)
    ax.grid(alpha=0.3)
    fig.tight_layout()
    png = os.path.join(DATA, f"{unit}_tvla.png")
    fig.savefig(png, dpi=150)
    print("plot: " + os.path.relpath(png, ss.ROOT))


def main():
    global PORT
    ap = argparse.ArgumentParser()
    ap.add_argument("what", choices=("check", "spa", "tvla"))
    ap.add_argument("--unit", choices=("k", "n"), default="k")
    ap.add_argument("--n", type=int, default=None, help="traces per group (spa: 500 / 200, tvla: 2000 / 1000)")
    ap.add_argument("--set", type=int, default=1, choices=(1, 2))
    ap.add_argument("--replot", action="store_true", help="only analyse the saved traces")
    ap.add_argument("--port", default="COM4")
    a = ap.parse_args()
    PORT = a.port
    os.makedirs(DATA, exist_ok=True)
    u = UNITS[a.unit]
    if a.what == "check":
        b = board()
        b.close()
    elif a.what == "spa":
        a.n = a.n or (500 if a.unit == "k" else 200)
        path = os.path.join(DATA, f"{a.unit}_spa.npz")
        if not a.replot:
            run_spa(a, u, path)
        report_spa(a.unit, path)
    else:
        a.n = a.n or (2000 if a.unit == "k" else 1000)
        if not a.replot:
            run_tvla(a, u, os.path.join(DATA, f"{a.unit}_tvla{a.set}.npz"))
        report_tvla(a.unit)


if __name__ == "__main__":
    main()
