#!/usr/bin/env bash
# scripts/synth_sweep.sh - array-size sweep for the FPGA "virtual board" flow (M8 step 6).
#
# Runs scripts/synth.sh for square arrays (ROWS = COLS = N) and collects one table:
# logic, multipliers, block RAM, Fmax and whether the timing target was met.
# Results are also written to results/synth_size_sweep.csv.
#
# Usage (from the repo root, after: source ~/oss-cad-suite/environment):
#   bash scripts/synth_sweep.sh                         # sizes 2 4 6 8 on the ECP5-45F at 100 MHz
#   bash scripts/synth_sweep.sh --sizes "4 8" --freq 80 --seed 2
# Options: --sizes "N N ..."  --device 25k|45k|85k  --freq MHz  --seed N  --k-depth N
# A size that does not fit the device (for example 6x6 needs 36 multipliers, an
# ECP5-25F has 28) is listed as "failed" and the sweep goes on.

set -euo pipefail

SIZES="2 4 6 8"; DEVICE=45k; FREQ=100; SEED=1; K_DEPTH=16
while [ $# -gt 0 ]; do
    case "$1" in
        --sizes)   SIZES="$2";   shift 2 ;;
        --device)  DEVICE="$2";  shift 2 ;;
        --freq)    FREQ="$2";    shift 2 ;;
        --seed)    SEED="$2";    shift 2 ;;
        --k-depth) K_DEPTH="$2"; shift 2 ;;
        *) echo "synth_sweep.sh: unknown option '$1' (see the header of this file)" >&2; exit 2 ;;
    esac
done

[ -f scripts/synth.sh ] || { echo "synth_sweep.sh: run this from the repo root" >&2; exit 2; }
mkdir -p results
CSV=results/synth_size_sweep.csv
echo "size,lut4,carry,ff,mult,lut_ram,block_ram,fmax_mhz,timing" > "$CSV"

# value of one summary line: the first number after the colon
field() { awk -F': *' -v k="$1" 'index($1, k) == 1 { split($2, a, " "); print a[1]; exit }' "$2"; }

for N in $SIZES; do
    TAG="sweep_${N}x${N}_k${K_DEPTH}_${DEVICE}_f${FREQ}_s${SEED}"
    echo "== ${N}x${N} (K_DEPTH=$K_DEPTH, ECP5-$DEVICE, ${FREQ} MHz target, seed $SEED)" >&2
    if bash scripts/synth.sh --rows "$N" --cols "$N" --k-depth "$K_DEPTH" --device "$DEVICE" \
            --freq "$FREQ" --seed "$SEED" --tag "$TAG" >/dev/null 2>&1; then
        S="build/synth/$TAG/summary.txt"
        MET=$(grep '^Fmax' "$S" | sed -E 's/.*MHz: (met|NOT met|unknown)\).*/\1/')
        echo "${N}x${N},$(field LUT4 "$S"),$(field Carry "$S"),$(field Flip-flops "$S"),$(field Multipliers "$S"),$(field 'LUT RAM' "$S"),$(field 'Block RAM' "$S"),$(field Fmax "$S"),$MET" >> "$CSV"
    else
        echo "${N}x${N},failed,-,-,-,-,-,-,failed (see build/synth/$TAG/)" >> "$CSV"
    fi
done

awk -F, '{ printf "%-6s %7s %7s %7s %6s %8s %10s %10s  %s\n", $1, $2, $3, $4, $5, $6, $7, $8, $9 }' "$CSV"
echo "Saved: $CSV"
