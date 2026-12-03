#!/usr/bin/env bash
# scripts/ppa_synth.sh - M10 step 2: synthesis data for every PPA design point.
#
# Runs scripts/synth.sh for square arrays x PING_PONG 0/1 x several placer seeds and
# writes one raw row per run to results/ppa_synth.csv (no averaging here: the
# report script takes the median over seeds). Same settings for every point:
# 8-bit data, 32-bit accumulator, K_DEPTH 16, ECP5-45F, 100 MHz target.
#
# Usage (from the repo root, after: source ~/oss-cad-suite/environment):
#   bash scripts/ppa_synth.sh                          # sizes 1 2 4 8, PING_PONG 0 1, seeds 1 2 3 (24 runs)
#   bash scripts/ppa_synth.sh --sizes "1 4" --seeds "1" --out /tmp/test.csv
# Options: --sizes "N ..."  --seeds "S ..."  --freq MHz  --device 25k|45k|85k  --k-depth N  --out FILE
# A run that fails (for example a size that does not fit the device) is written as
# "failed" and the script goes on.

set -euo pipefail

SIZES="1 2 4 8"; SEEDS="1 2 3"; FREQ=100; DEVICE=45k; K_DEPTH=16; OUT=results/ppa_synth.csv
while [ $# -gt 0 ]; do
    case "$1" in
        --sizes)   SIZES="$2";   shift 2 ;;
        --seeds)   SEEDS="$2";   shift 2 ;;
        --freq)    FREQ="$2";    shift 2 ;;
        --device)  DEVICE="$2";  shift 2 ;;
        --k-depth) K_DEPTH="$2"; shift 2 ;;
        --out)     OUT="$2";     shift 2 ;;
        *) echo "ppa_synth.sh: unknown option '$1' (see the header of this file)" >&2; exit 2 ;;
    esac
done

[ -f scripts/synth.sh ] || { echo "ppa_synth.sh: run this from the repo root" >&2; exit 2; }
mkdir -p "$(dirname "$OUT")"
echo "size,ping_pong,seed,lut4,carry,ff,mult,lut_ram,block_ram,fmax_mhz,timing" > "$OUT"

# value of one summary line: the first number after the colon
field() { awk -F': *' -v k="$1" 'index($1, k) == 1 { split($2, a, " "); print a[1]; exit }' "$2"; }

for N in $SIZES; do
  for PP in 0 1; do
    for S in $SEEDS; do
      TAG="ppa_${N}x${N}_pp${PP}_k${K_DEPTH}_${DEVICE}_f${FREQ}_s${S}"
      echo "== ${N}x${N} PING_PONG=$PP seed $S" >&2
      if bash scripts/synth.sh --rows "$N" --cols "$N" --k-depth "$K_DEPTH" --ping-pong "$PP" \
              --device "$DEVICE" --freq "$FREQ" --seed "$S" --tag "$TAG" >/dev/null 2>&1; then
        F="build/synth/$TAG/summary.txt"
        MET=$(grep '^Fmax' "$F" | sed -E 's/.*MHz: (met|NOT met|unknown)\).*/\1/')
        echo "${N}x${N},$PP,$S,$(field LUT4 "$F"),$(field Carry "$F"),$(field Flip-flops "$F"),$(field Multipliers "$F"),$(field 'LUT RAM' "$F"),$(field 'Block RAM' "$F"),$(field Fmax "$F"),$MET" >> "$OUT"
      else
        echo "${N}x${N},$PP,$S,failed,-,-,-,-,-,-,failed (see build/synth/$TAG/)" >> "$OUT"
      fi
    done
  done
done
column -s, -t "$OUT" 2>/dev/null || cat "$OUT"
echo "Saved: $OUT"