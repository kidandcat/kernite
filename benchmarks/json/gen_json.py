#!/usr/bin/env python3
"""Deterministic synthetic JSON generator and parity verifier for kjson."""
import argparse
import json
import os
import random
import subprocess
import sys


def make_record(rng, idx):
    return {
        "id": idx,
        "name": f"node-{idx:06d}",
        "active": (idx % 3) != 0,
        "note": None if (idx % 7) == 0 else f"line \"q{idx & 15}\"\\ok\t{idx % 100}",
        "score": round(rng.uniform(-500.0, 500.0), 4),
        "coords": [round(rng.uniform(-180.0, 180.0), 3), round(rng.uniform(-90.0, 90.0), 3)],
        "tags": ["kernite", "c99", f"g{idx & 7}", "verified" if (idx & 1) == 0 else "bench"],
        "meta": {
            "retries": idx % 5,
            "latency_ms": round(rng.uniform(0.1, 42.5), 2),
            "shard": idx % 16,
            "owner": f"svc-{idx % 12}",
        },
    }


def generate_json(out_path, target_bytes):
    os.makedirs(os.path.dirname(os.path.abspath(out_path)), exist_ok=True)
    rng = random.Random(20261224)
    written = 0
    idx = 0
    with open(out_path, "w", encoding="utf-8") as f:
        header = '{"version":1,"source":"kernite-bench","items":['
        f.write(header)
        written += len(header)
        first = True
        while written < target_bytes:
            chunk = json.dumps(make_record(rng, idx), separators=(",", ":"))
            prefix = "" if first else ","
            f.write(prefix)
            f.write(chunk)
            written += len(prefix) + len(chunk)
            first = False
            idx += 1
        footer = f'],"count":{idx}}}'
        f.write(footer)
        written += len(footer)
    print(f"Generated {out_path}: {written:,} bytes ({idx:,} records)")


def count_json(obj, st):
    if isinstance(obj, dict):
        st["objs"] += 1
        for k, v in obj.items():
            st["strs"] += 1
            count_json(v, st)
    elif isinstance(obj, list):
        st["arrs"] += 1
        for item in obj:
            count_json(item, st)
    elif isinstance(obj, str):
        st["strs"] += 1
    elif isinstance(obj, bool):
        st["bools"] += 1
    elif isinstance(obj, int):
        st["ints"] += 1
        st["sum"] += float(obj)
    elif isinstance(obj, float):
        st["floats"] += 1
        st["sum"] += obj
    elif obj is None:
        st["nulls"] += 1


def check_parity(json_path, kjson_bin, warmup, runs):
    with open(json_path, "r", encoding="utf-8") as f:
        data = json.load(f)
    st = {"objs": 0, "arrs": 0, "strs": 0, "ints": 0, "floats": 0, "bools": 0, "nulls": 0, "sum": 0.0}
    count_json(data, st)

    out = subprocess.check_output([kjson_bin, json_path, str(warmup), str(runs)], text=True)
    print(out, end="")
    parity_line = None
    for line in out.splitlines():
        if line.startswith("PARITY "):
            parity_line = line
            break
    if parity_line is None:
        raise RuntimeError("kjson output missing PARITY line")

    kv = {}
    for tok in parity_line.split()[1:]:
        k, v = tok.split("=", 1)
        kv[k] = v

    for key in ("objs", "arrs", "strs", "ints", "floats", "bools", "nulls"):
        got = int(kv[key])
        exp = st[key]
        if got != exp:
            raise RuntimeError(f"parity mismatch for {key}: got {got}, expected {exp}")

    got_sum = float(kv["sum"])
    exp_sum = st["sum"]
    if abs(got_sum - exp_sum) > max(1.0, abs(exp_sum) * 1e-6):
        raise RuntimeError(f"parity mismatch for sum: got {got_sum}, expected {exp_sum:.4f}")
    print(f"OK: JSON parity verified ({st['objs']} objs, {st['arrs']} arrs, {st['strs']} strs, sum={exp_sum:.4f})")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--size-kb", type=int, default=0)
    ap.add_argument("--size-mb", type=int, default=0)
    ap.add_argument("--out", type=str, default="")
    ap.add_argument("--check-parity", nargs=argparse.REMAINDER)
    args = ap.parse_args()

    if args.check_parity is not None:
        if len(args.check_parity) < 2:
            ap.error("--check-parity requires <json_file> <kjson_bin> [warmup] [runs]")
        jp = args.check_parity[0]
        kb = args.check_parity[1]
        warmup = int(args.check_parity[2]) if len(args.check_parity) > 2 else 2
        runs = int(args.check_parity[3]) if len(args.check_parity) > 3 else 5
        check_parity(jp, kb, warmup, runs)
        return

    if not args.out:
        ap.error("--out is required when generating JSON")
    target = args.size_mb * 1024 * 1024 if args.size_mb > 0 else (args.size_kb * 1024 if args.size_kb > 0 else 10 * 1024 * 1024)
    generate_json(args.out, target)


if __name__ == "__main__":
    main()
