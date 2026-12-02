# Configurable Matrix-Multiplication Accelerator (SystemVerilog)

Design, verification, FPGA implementation and performance analysis of a
parameterised MAC-array based matrix-multiplication accelerator.

## Status
Milestones 0-9 complete (RTL, verification, parameterisation, advanced
verification, FPGA implementation, performance analysis). Milestone 8 was
done with an open-source flow (Yosys + nextpnr-ecp5) targeting Lattice ECP5;
no hardware has been run yet. Milestone 9 measured throughput and latency in
simulation and added one optimisation, ping-pong operand banks. See
CLAUDE.md for the roadmap and the per-milestone design notes.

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
- One-command regression: `bash scripts/sweep.sh` (86 checks)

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
- /tb       testbenches (perf_tb.sv measures cycles per job)
- /scripts  sweep.sh (regression), mutate.py (mutation testing),
            perf.sh (performance runs), synth.sh (synthesis +
            place-and-route), synth_sweep.sh (size sweep)
- /docs     architecture notes (to come)
- /results  performance numbers, synthesis reports
- /python   golden reference models (to come)
- /fpga     board wrapper and pin constraints
