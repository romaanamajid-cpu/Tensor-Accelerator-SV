#!/usr/bin/env bash
# scripts/ppa_perf.sh - M10 step 4: cycles for the fixed workload at every design point.
#
# Compiles and runs tb/workload_tb.sv (a whole M x N x K matmul, tiled and K-split)
# for square arrays x PING_PONG 0/1 and writes one row per point to
# results/ppa_perf.csv. Stops with an error if any run is not "RESULT: PASS".
#
# Usage (from the repo root):
#   bash scripts/ppa_perf.sh                         # sizes 1 2 4 8, PING_PONG 0 1, 32x32x32, K_DEPTH 16
#   bash scripts/ppa_perf.sh --sizes "4" --m 10 --n 6 --k 20 --out /tmp/t.csv
# Options: --sizes "N ..."  --m M  --n N  --k K  --k-depth N  --out FILE
# expected = -1 means the closed-form model does not apply to that run (the loads
# would not fit under the running job); the measured cycles are still valid.

set -u
cd "$(dirname "$0")/.."

SIZES="1 2 4 8"; M=32; N=32; K=32; K_DEPTH=16; OUT=results/ppa_perf.csv
while [ $# -gt 0 ]; do
    case "$1" in
        --sizes)   SIZES="$2";   shift 2 ;;
        --m)       M="$2";       shift 2 ;;
        --n)       N="$2";       shift 2 ;;
        --k)       K="$2";       shift 2 ;;
        --k-depth) K_DEPTH="$2"; shift 2 ;;
        --out)     OUT="$2";     shift 2 ;;
        *) echo "ppa_perf.sh: unknown option '$1' (see the header of this file)" >&2; exit 2 ;;
    esac
done

RTL="rtl/mac_unit.sv rtl/mac_pe.sv rtl/mac_array.sv rtl/skew_buffer.sv rtl/matrix_engine.sv rtl/operand_buffer.sv rtl/tile_ctrl.sv rtl/tensor_core.sv"
mkdir -p sim "$(dirname "$OUT")"
echo "size,ping_pong,m,n,k,k_depth,jobs,cycles,expected,macs" > "$OUT"
fail=0
for S in $SIZES; do
  for PP in 0 1; do
    exe="sim/ppa_perf_${S}x${S}_pp${PP}.vvp"
    iverilog -g2012 -Pworkload_tb.ROWS=$S -Pworkload_tb.COLS=$S -Pworkload_tb.PING_PONG=$PP \
        -Pworkload_tb.M=$M -Pworkload_tb.N=$N -Pworkload_tb.K=$K -Pworkload_tb.K_DEPTH=$K_DEPTH \
        -o "$exe" $RTL tb/workload_tb.sv || { echo "ppa_perf.sh: compile failed (${S}x${S}, PING_PONG=$PP)" >&2; exit 1; }
    log=$(vvp "$exe")
    line=$(echo "$log" | grep '^WORKLOAD')
    if echo "$log" | grep -q 'RESULT: PASS' && [ -n "$line" ]; then
        val() { echo "$line" | tr ' ' '\n' | sed -n "s/^$1=//p"; }
        echo "${S}x${S},$PP,$M,$N,$K,$K_DEPTH,$(val jobs),$(val cycles),$(val expected),$(val macs)" >> "$OUT"
        echo "${S}x${S} PING_PONG=$PP: $(val cycles) cycles  PASS" >&2
    else
        echo "${S}x${S} PING_PONG=$PP: FAIL" >&2; echo "$log" | grep FAIL >&2
        echo "${S}x${S},$PP,$M,$N,$K,$K_DEPTH,failed,-,-,-" >> "$OUT"; fail=1
    fi
  done
done
column -s, -t "$OUT" 2>/dev/null || cat "$OUT"
echo "Saved: $OUT"
exit $fail