#!/usr/bin/env bash
# M9: run perf_tb for the single-bank core (baseline) and the ping-pong core at
# three array sizes. Writes results/perf_baseline.txt and results/perf_pingpong.txt.
# Usage (from the repo root): bash scripts/perf.sh
set -u
cd "$(dirname "$0")/.."
RTL="rtl/mac_unit.sv rtl/mac_pe.sv rtl/mac_array.sv rtl/skew_buffer.sv rtl/matrix_engine.sv rtl/operand_buffer.sv rtl/tile_ctrl.sv rtl/tensor_core.sv"
mkdir -p sim results
fail=0
for pp in 0 1; do
  if [ "$pp" = 0 ]; then out=results/perf_baseline.txt; else out=results/perf_pingpong.txt; fi
  : > "$out"
  for cfg in "4 4 16" "2 2 16" "8 8 32"; do
    set -- $cfg
    exe=sim/perf_pp${pp}_$1x$2.vvp
    iverilog -g2012 -Pperf_tb.PING_PONG=$pp -Pperf_tb.ROWS=$1 -Pperf_tb.COLS=$2 \
        -Pperf_tb.K_DEPTH=$3 -o "$exe" $RTL tb/perf_tb.sv \
        || { echo "compile failed (size $cfg, PING_PONG=$pp)"; exit 1; }
    vvp "$exe" | grep -v "finish called" >> "$out"
  done
  n=$(grep -c "RESULT: PASS" "$out")
  echo "PING_PONG=$pp: $n of 3 runs PASS -> $out"
  [ "$n" = 3 ] || fail=1
done
echo
echo "4x4, K=16, full tile, load + job + readout (cycles per job, utilisation):"
echo "  single bank  : $(grep -m1 ' 16  4  4    1 ' results/perf_baseline.txt | cut -d'|' -f5)  (mode 2, load-and-go)"
echo "  ping-pong    : $(grep -m1 ' 16  4  4    1 ' results/perf_pingpong.txt | cut -d'|' -f6)  (mode 3)"
exit $fail