#!/usr/bin/env python3
"""scripts/ppa_report.py - M10 step 7: merge the PPA results into tables.

Reads results/ppa_synth.csv, ppa_perf.csv, ppa_toggles.csv and ppa_sw.csv (all made by
the scripts/ppa_*.sh scripts and sw_baseline) and writes
  results/ppa_summary.csv   one row per design point (machine readable)
  results/ppa_report.md     three tables plus the limits, ready to paste into the README
and prints the tables. Standard library only.

Usage (repo root):  python3 -I scripts/ppa_report.py [--dir results]

Derived numbers, all from the measured inputs:
  Fmax          median over the placer seeds (min-max and "met" count shown)
  time          cycles for the workload / median Fmax (cycles are exact, Fmax is not)
  MAC/s         MACs of the workload / time
  utilisation   MACs / (ROWS*COLS*cycles)
  speedup, area ratios are against the 1x1 PING_PONG=0 point (the single-MAC baseline)
"""
import csv
import os
import statistics
import sys


def rows(path):
    with open(path, newline="") as f:
        return list(csv.DictReader(f))


def main(d):
    synth = rows(os.path.join(d, "ppa_synth.csv"))
    perf = {(r["size"], r["ping_pong"]): r for r in rows(
        os.path.join(d, "ppa_perf.csv"))}
    tog = {(r["size"], r["ping_pong"]): r for r in rows(
        os.path.join(d, "ppa_toggles.csv"))}
    sw = rows(os.path.join(d, "ppa_sw.csv"))

    points = []
    for key in sorted(perf, key=lambda k: (int(k[0].split("x")[0]), int(k[1]))):
        size, pp = key
        runs = [r for r in synth if r["size"] == size and r["ping_pong"] == pp]
        if not runs or any(r["lut4"] == "failed" for r in runs) or perf[key]["cycles"] == "-":
            sys.exit(
                f"ppa_report.py: missing or failed data for {size} PING_PONG={pp}")
        for col in ("lut4", "ff", "mult", "lut_ram", "block_ram"):
            if len({r[col] for r in runs}) != 1:
                print(
                    f"warning: {col} differs between seeds for {size} PP={pp}", file=sys.stderr)
        fm = [float(r["fmax_mhz"]) for r in runs]
        n = int(size.split("x")[0])
        macs = int(perf[key]["macs"])
        cyc = int(perf[key]["cycles"])
        fmed = statistics.median(fm)
        t_us = cyc / fmed                      # cycles / MHz = microseconds
        p = dict(size=size, pp=int(pp), n=n, lut4=int(runs[0]["lut4"]), ff=int(runs[0]["ff"]),
                 mult=int(runs[0]["mult"]), lut_ram=int(runs[0]["lut_ram"]),
                 block_ram=int(runs[0]["block_ram"]), fmax_med=fmed, fmax_min=min(fm), fmax_max=max(fm),
                 met=sum(r["timing"] == "met" for r in runs), nseeds=len(runs),
                 cycles=cyc, macs=macs, util=100.0 * macs / (n * n * cyc), time_us=t_us,
                 macs_per_s=macs / (t_us * 1e-6), toggles_per_mac=float(tog[key]["toggles_per_mac"]))
        p["macs_per_s_per_klut"] = p["macs_per_s"] / (p["lut4"] / 1000.0)
        p["macs_per_s_per_mult"] = p["macs_per_s"] / p["mult"]
        points.append(p)

    base = next(p for p in points if p["n"] == 1 and p["pp"] == 0)
    for p in points:
        p["speedup"] = base["time_us"] / p["time_us"]
        p["lut_ratio"] = p["lut4"] / base["lut4"]

    with open(os.path.join(d, "ppa_summary.csv"), "w", newline="") as f:
        cols = ["size", "pp", "lut4", "ff", "mult", "lut_ram", "block_ram", "fmax_med", "fmax_min", "fmax_max",
                "met", "nseeds", "cycles", "macs", "util", "time_us", "macs_per_s", "speedup", "lut_ratio",
                "macs_per_s_per_klut", "macs_per_s_per_mult", "toggles_per_mac"]
        w = csv.writer(f)
        w.writerow(cols)
        for p in points:
            w.writerow([f"{p[c]:.6g}" if isinstance(
                p[c], float) else p[c] for c in cols])

    L = []
    macs = points[0]["macs"]
    L.append(f"Workload: {perf[(points[0]['size'], '0')]['m']}x{perf[(points[0]['size'], '0')]['n']}x"
             f"{perf[(points[0]['size'], '0')]['k']} int8 matmul ({macs} MACs), K_DEPTH {perf[(points[0]['size'], '0')]['k_depth']}, "
             f"ECP5-45F, 100 MHz target, placer seeds {points[0]['nseeds']}.\n")
    L.append("**Table 1 - area and clock (Yosys + nextpnr, native tools)**\n")
    L.append(
        "| Design | LUT4 | FF | Mult | LUT RAM | Fmax median (min-max) MHz | 100 MHz met |")
    L.append("|---|---:|---:|---:|---:|---:|---:|")
    for p in points:
        L.append(f"| {p['size']} PP={p['pp']} | {p['lut4']} | {p['ff']} | {p['mult']} | {p['lut_ram']} | "
                 f"{p['fmax_med']:.1f} ({p['fmax_min']:.1f}-{p['fmax_max']:.1f}) | {p['met']}/{p['nseeds']} |")
    L.append("\n**Table 2 - the workload on each design point**\n")
    L.append("| Design | Cycles | Util % | Time us | MMAC/s | Speedup vs 1x1 | LUT4 vs 1x1 | MMAC/s per kLUT4 | MMAC/s per mult | Toggles per MAC |")
    L.append("|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|")
    for p in points:
        L.append(f"| {p['size']} PP={p['pp']} | {p['cycles']} | {p['util']:.1f} | {p['time_us']:.1f} | "
                 f"{p['macs_per_s']/1e6:.0f} | {p['speedup']:.1f}x | {p['lut_ratio']:.1f}x | "
                 f"{p['macs_per_s_per_klut']/1e6:.0f} | {p['macs_per_s_per_mult']/1e6:.1f} | {p['toggles_per_mac']:.1f} |")
    L.append("\n**Table 3 - software reference (plain C, one thread, this Mac)**\n")
    L.append("| Variant | Time us | MMAC/s | vs best FPGA point |")
    L.append("|---|---:|---:|---:|")
    best = min(points, key=lambda p: p["time_us"])
    for r in sw:
        t_us = float(r["ns_per_matmul"]) / 1000.0
        L.append(f"| C {r['variant']} | {t_us:.2f} | {float(r['macs_per_second'])/1e6:.0f} | "
                 f"CPU {best['time_us']/t_us:.0f}x faster than {best['size']} PP={best['pp']} |")
    L.append("\n**Limits.** Cycles are exact (simulation, checked against closed-form formulas). Fmax is from "
             "nextpnr on an ECP5 model with no board: out-of-context core, one clock, no I/O timing, and it moves "
             "by a few MHz with the seed and tool version (hence the median and the range). Time = cycles / median "
             "Fmax, so it uses the achieved clock even where the 100 MHz target is missed. Area is what Yosys "
             "maps, not a placed-and-measured board. Toggles per MAC is a relative switching-activity proxy from "
             "zero-delay RTL simulation (no clock tree, glitches, wire capacitance or buffer-RAM contents): it is "
             "NOT power, and no power was measured. The software row is a GHz CPU with caches and is context "
             "only; no area or power comparison with it is made. No hardware run.")
    text = "\n".join(L) + "\n"
    with open(os.path.join(d, "ppa_report.md"), "w") as f:
        f.write(text)
    print(text)
    print(f"Saved: {d}/ppa_summary.csv  {d}/ppa_report.md")


if __name__ == "__main__":
    d = "results"
    if len(sys.argv) == 3 and sys.argv[1] == "--dir":
        d = sys.argv[2]
    elif len(sys.argv) != 1:
        sys.exit(__doc__)
    main(d)
