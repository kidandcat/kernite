#!/usr/bin/env python3
"""Generate 10M and 100M row datasets, verify exact diff parity, and time both binaries."""
import os
import subprocess
import sys
import time


def run_one(out_dir, gen_bin, kn_bin, c_bin, label, rows):
    path = os.path.join(out_dir, f"rows_{label}.txt")
    try:
        subprocess.run([gen_bin, str(rows), path], check=True)
        sz = os.path.getsize(path)
        o_kn = subprocess.check_output([kn_bin, path])
        o_c = subprocess.check_output([c_bin, path, "8"])
        if o_kn != o_c:
            raise RuntimeError(f"parity mismatch on {label}")
        for name, cmd in [("k100m_rows", [kn_bin, path]), ("c_100m_rows", [c_bin, path, "8"])]:
            for _ in range(3):
                subprocess.run(cmd, stdout=subprocess.DEVNULL, check=True)
            ts = []
            for _ in range(7):
                t0 = time.perf_counter_ns()
                subprocess.run(cmd, stdout=subprocess.DEVNULL, check=True)
                ts.append((time.perf_counter_ns() - t0) / 1e6)
            ts.sort()
            med = ts[len(ts) // 2]
            best = ts[0]
            mbs = (sz / 1048576.0) / (med / 1000.0)
            print(f"{label:>4s} ({sz/1048576:6.1f} MiB)  {name:12s}  med={med:7.2f} ms  best={best:7.2f} ms  med_mbs={mbs:7.1f} MB/s  parity=OK")
    finally:
        if os.path.exists(path):
            os.remove(path)


def main():
    out_dir, gen_bin, kn_bin, c_bin = sys.argv[1:5]
    run_one(out_dir, gen_bin, kn_bin, c_bin, "10M", 10_000_000)
    run_one(out_dir, gen_bin, kn_bin, c_bin, "100M", 100_000_000)


if __name__ == "__main__":
    main()
