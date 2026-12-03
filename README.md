# Configurable Matrix-Multiplication Accelerator (SystemVerilog)

Design, verification, FPGA implementation and performance analysis of a
parameterised MAC-array based matrix-multiplication accelerator.

## Status
Milestones 0-10 complete (RTL, verification, parameterisation, advanced
verification, FPGA implementation, performance analysis, PPA comparison).
Milestone 8 was done with an open-source flow (Yosys + nextpnr-ecp5)
targeting Lattice ECP5; no hardware has been run yet. Milestone 9 measured
throughput and latency in simulation and added one optimisation, ping-pong
operand banks. Milestone 10 compared eight design points (array size x
ping-pong) on one fixed workload; power could not be measured. See CLAUDE.md
for the roadmap and the per-milestone design notes.

## Design
Output-stationary systolic MAC array (ROWS x COLS, signed DATA_WIDTH
operands, wrapping ACC_WIDTH accumulators) with input skew buffers, operand
buffers and a job controller. Everything is parameterised and checks its own
parameters.

## Verification
- Self-checking golden-model testbenches for every block
- Coverage-driven constrained-random testbench (50 manual bins, seeded)
- Mutation testing (scripts/mutate.py): 40 injected bugs across 4
  testbenches, plus 9 ping-pong bugs for the PING_PONG=1 core
  (`--pp 1`); the same 5 mutants survive in both modes (known gaps)
- One-command regression: `bash scripts/sweep.sh` (94 checks)

## Performance (M9)
Cycle counts come from simulation (`tb/perf_tb.sv`, `bash scripts/perf.sh`),
checked against closed-form formulas and a golden model. Utilisation is
MACs done (m x n x K) over cycles per job x number of multipliers.
Cycles per job is the steady-state period of back-to-back full-tile jobs
that must load their own operands (load-and-go); ping-pong hides that load
behind the running job:

| Array, K | Single bank | Ping-pong | Utilisation |
|----------|-------------|-----------|-------------|
| 2x2, 16  | 38 cycles   | 23 cycles | 42.1% -> 69.6% |
| 4x4, 16  | 44 cycles   | 29 cycles | 36.4% -> 55.2% |
| 8x8, 32  | 88 cycles   | 57 cycles | 36.4% -> 56.1% |

- `PING_PONG=1` doubles the operand buffer into two banks: the next job's
  operands load into one bank while the current job runs from the other
  (default `PING_PONG=0` is unchanged).
- Cost, 4x4 K16 on an ECP5-25F (100 MHz target, 3 seeds): 486 -> 556 LUT4
  (+14%), 942 -> 943 FF, 16 -> 32 LUT RAM, same 16 multipliers. Fmax is about
  100 MHz both ways (101-105 MHz vs 99-103 MHz), inside seed and tool noise.
- Limits: simulation only, no hardware; the board wrapper and
  `tensor_core_cr_tb` use the single-bank mode; partial tiles keep the fixed
  done latency of a full tile (measured, not optimised).
- Left for later: readout / next-job overlap, a pipeline register after the
  block-RAM buffer, tighter partial-tile latency.

## PPA comparison (M10)
One fixed workload on eight design points: a 32x32x32 int8 matmul (32768
MACs), tiled by the array size, K split into two chunks of 16 (K_DEPTH 16),
run by a host model (`tb/workload_tb.sv`) that checks every result and counts
cycles from the first load to the end of the last job. Design points: square
arrays 1x1 (the single-MAC baseline: same controller and buffers), 2x2, 4x4,
8x8, each with `PING_PONG` 0 and 1. Area and Fmax: Yosys + nextpnr-ecp5
(ECP5-45F, 100 MHz target, native tools), 3 placer seeds, median Fmax.
Time = cycles / median Fmax.

| Design | LUT4 | Mult | Fmax MHz (median) | Cycles | Util | Time (us) | Speedup | MMAC/s per kLUT4 | Toggles per MAC |
|--------|-----:|-----:|------------------:|-------:|-----:|----------:|--------:|-----------------:|----------------:|
| 1x1 PP=0 |   83 |  1 | 105.3 | 70656 | 46.4% | 670.8 |  1.0x | 589  | 188.4 |
| 1x1 PP=1 |  102 |  1 | 100.4 | 39952 | 82.0% | 398.0 |  1.7x | 807  | 189.0 |
| 2x2 PP=0 |  138 |  4 | 107.8 | 18944 | 43.2% | 175.8 |  3.8x | 1351 | 134.5 |
| 2x2 PP=1 |  171 |  4 | 106.0 | 11280 | 72.6% | 106.4 |  6.3x | 1801 | 134.6 |
| 4x4 PP=0 |  486 | 16 | 103.1 |  5376 | 38.1% |  52.1 | 12.9x | 1294 | 111.0 |
| 4x4 PP=1 |  556 | 16 | 103.0 |  3472 | 59.0% |  33.7 | 19.9x | 1748 | 111.0 |
| 8x8 PP=0 | 2093 | 64 |  81.6 |  1664 | 30.8% |  20.4 | 32.9x | 768  | 100.0 |
| 8x8 PP=1 | 2217 | 64 |  79.6 |  1200 | 42.7% |  15.1 | 44.5x | 981  | 100.0 |

Speedup is against 1x1 PP=0. The full tables (FF, LUT RAM, Fmax range, how
many seeds met 100 MHz) are in `results/ppa_report.md` and
`results/ppa_summary.csv`.

What the numbers show:
- Speed grows more slowly than the multiplier count. 16x the multipliers
  (4x4) gives 12.9x, and 64x (8x8) gives 32.9x, because utilisation falls
  (46% -> 38% -> 31% on this workload) and the 8x8 clock is slower.
- Ping-pong is the better deal at every size: 1.35x to 1.7x faster for
  +6% to +24% LUT4 (the extra bank matters less as the array grows). Its
  Fmax effect is inside seed noise.
- The 8x8 array reaches about 80 MHz and misses 100 MHz in all 3 seeds
  (cause not investigated). 1x1 to 4x4 meet it in most seeds.
- MMAC/s per LUT4 peaks at 2x2 and 4x4 with ping-pong (about 1750-1800,
  against 589 for the single-MAC baseline). MMAC/s per multiplier falls as the
  array grows. LUT4 is not the whole area: the multipliers are hard blocks.

Power: **not measured.** The open-source flow used here has no power
estimate, and the vendor tools do not run on macOS. The only number is
toggles per MAC: signal bit changes inside the core during the workload,
divided by MACs, from a zero-delay RTL simulation. It is a relative
switching-activity proxy for comparing these design points (188 -> 100
as the array grows: the MAC-array part stays about constant, the control,
load and idle part shrinks because there are fewer jobs; ping-pong changes it
by under 1%). It excludes the clock tree, glitches, wire capacitance, leakage
and the buffer RAM contents, and it is not watts.

Software reference, plain C on this Mac (one thread, `-O2`): 2.58 us per
matmul for the row-friendly loop order (6.87 us for the textbook order),
about 6x faster than the best FPGA point (15.1 us). That is expected for a
GHz CPU with caches against a core at 80-100 MHz; it is context only, and no
area or power comparison with the CPU is made.

Limits: Fmax comes from nextpnr on a model of the chip (out-of-context core,
no pins, one clock) and moves by a few MHz with seed and tool version; area is
what Yosys maps, not a placed board; cycle counts are exact but only for this
workload and these host loading rules (one slice per cycle); no hardware run.

Reproduce (repo root, after `source ~/oss-cad-suite/environment`):

    bash scripts/ppa_synth.sh        # 24 synthesis runs (about 15 minutes)
    bash scripts/ppa_perf.sh         # cycles for the workload
    bash scripts/ppa_toggles.sh      # switching-activity proxy
    cc -O2 -o sim/sw_baseline scripts/sw_baseline.c && ./sim/sw_baseline results/ppa_sw.csv
    python3 -I scripts/ppa_report.py # tables -> results/ppa_report.md

## FPGA implementation (Lattice ECP5, open-source flow)
Setup: `source ~/oss-cad-suite/environment`, then `bash scripts/synth.sh`
(`--ping-pong 1` for the ping-pong core).

- Synchronous reset throughout (half the LUTs of asynchronous reset on ECP5)
- `RAM_STYLE` parameter (auto / distributed / block) for the operand buffers
- `fpga/board_top.sv`: self-checking board wrapper (power-on reset, loads a
  fixed test matrix, runs a job, compares the result). LED steady = PASS,
  blinking = FAIL. Pin file `fpga/colorlight_i9.lpf` (untested on hardware)
- Size sweep: `bash scripts/synth_sweep.sh` (results in
  `results/synth_size_sweep.csv`)

| Array | LUT4 | Multipliers | Fmax (MHz) |
|-------|------|-------------|------------|
| 2x2   | 135  | 4           | 105.9      |
| 4x4   | 492  | 16          | 103.2      |
| 6x6   | 1096 | 36          | 98.7       |
| 8x8   | 2095 | 64          | 81.4       |

Place-and-route estimates at a 100 MHz target (ECP5-45F, CABGA381).
Timing is seed and tool-version sensitive.

## Structure
- /rtl      synthesizable SystemVerilog RTL
- /tb       testbenches (perf_tb.sv measures cycles per job,
            workload_tb.sv runs a whole tiled matmul)
- /scripts  sweep.sh (regression), mutate.py (mutation testing),
            perf.sh (performance runs), synth.sh (synthesis +
            place-and-route), synth_sweep.sh (size sweep),
            ppa_synth.sh / ppa_perf.sh / ppa_toggles.sh / ppa_report.py /
            sw_baseline.c / toggles.py (M10 PPA comparison)
- /docs     architecture notes (to come)
- /results  performance numbers, synthesis reports
- /python   golden reference models (to come)
- /fpga     board wrapper and pin constraints
