# Configurable Matrix-Multiplication Accelerator (SystemVerilog)

Design, verification and FPGA implementation of a parameterised
MAC-array based matrix-multiplication accelerator.

## Status
Milestones 0-8 complete (RTL, verification, parameterisation, advanced
verification, FPGA implementation). Milestone 8 was done with an open-source
flow (Yosys + nextpnr-ecp5) targeting Lattice ECP5; no hardware has been
run yet. See CLAUDE.md for the roadmap and the per-milestone design notes.

## Design
Output-stationary systolic MAC array (ROWS x COLS, signed DATA_WIDTH
operands, wrapping ACC_WIDTH accumulators) with input skew buffers, operand
buffers and a job controller. Everything is parameterised and checks its own
parameters.

## Verification
- Self-checking golden-model testbenches for every block
- Coverage-driven constrained-random testbench (50 manual bins, seeded)
- Mutation testing: 40 injected bugs across 4 testbenches (scripts/mutate.py)
- One-command regression: `bash scripts/sweep.sh` (75 checks)

## FPGA implementation (Lattice ECP5, open-source flow)
Setup: `source ~/oss-cad-suite/environment`, then `bash scripts/synth.sh`.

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
- /tb       testbenches
- /scripts  sweep.sh (regression), mutate.py (mutation testing),
            synth.sh (synthesis + place-and-route), synth_sweep.sh (size sweep)
- /docs     architecture notes (to come)
- /results  waveforms, synthesis reports, performance data
- /python   golden reference models (to come)
- /fpga     board wrapper and pin constraints