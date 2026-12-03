#!/usr/bin/env bash
# scripts/ppa_toggles.sh - M10 step 6: switching-activity proxy for every design point.
#
# Runs tb/workload_tb.sv with a VCD dump of the core (tensor_core and everything inside),
# counts signal bit-toggles with scripts/toggles.py and writes results/ppa_toggles.csv.
# Toggles per MAC is a RELATIVE dynamic-energy proxy for comparing design points of this
# one design. It is not power and not energy in joules: zero-delay RTL simulation, no
# glitches, no capacitance, no operand-buffer RAM contents, not the synthesised netlist.
# The dump files are deleted after counting (the 1x1 run writes about 20 MB).
#
# Usage (from the repo root):
#   bash scripts/ppa_toggles.sh                       # sizes 1 2 4 8, PING_PONG 0 1, 32x32x32
#   bash scripts/ppa_toggles.sh --sizes "4" --out /tmp/t.csv
# Options: --sizes "N ..."  --m M  --n N  --k K  --k-depth N  --out FILE

set -u
cd "$(dirname "$0")/.."

SIZES="1 2 4 8"; M=32; N=32; K=32; K_DEPTH=16; OUT=results/ppa_toggles.csv
while [ $# -gt 0 ]; do
    case "$1" in
        --sizes)   SIZES="$2";   shift 2 ;;
        --m)       M="$2";       shift 2 ;;
        --n)       N="$2";       shift 2 ;;
        --k)       K="$2";       shift 2 ;;
        --k-depth) K_DEPTH="$2"; shift 2 ;;
        --out)     OUT="$2";     shift 2 ;;
        *) echo "ppa_toggles.sh: unknown option '$1' (see the header of this file)" >&2; exit 2 ;;
    esac
done

RTL="rtl/mac_unit.sv rtl/mac_pe.sv rtl/mac_array.sv rtl/skew_buffer.sv rtl/matrix_engine.sv rtl/operand_buffer.sv rtl/tile_ctrl.sv rtl/tensor_core.sv"
mkdir -p sim "$(dirname "$OUT")"
# generated helper (second top-level module that starts the dump); not a source file
cat > sim/toggle_dump.sv <<'SV'
module toggle_dump;
    string f;
    initial begin
        if (!$value$plusargs("vcd=%s", f)) f = "sim/toggle.vcd";
        $dumpfile(f);
        $dumpvars(0, workload_tb.dut);
    end
endmodule
SV
MACS=$((M * N * K))
echo "size,ping_pong,toggles_array,toggles_other,toggles_total,macs,toggles_per_mac" > "$OUT"
fail=0
for S in $SIZES; do
  for PP in 0 1; do
    exe="sim/ppa_tog_${S}x${S}_pp${PP}.vvp"; vcd="sim/ppa_tog_${S}x${S}_pp${PP}.vcd"
    iverilog -g2012 -Pworkload_tb.ROWS=$S -Pworkload_tb.COLS=$S -Pworkload_tb.PING_PONG=$PP \
        -Pworkload_tb.M=$M -Pworkload_tb.N=$N -Pworkload_tb.K=$K -Pworkload_tb.K_DEPTH=$K_DEPTH \
        -s workload_tb -s toggle_dump -o "$exe" $RTL tb/workload_tb.sv sim/toggle_dump.sv \
        || { echo "ppa_toggles.sh: compile failed (${S}x${S}, PING_PONG=$PP)" >&2; exit 1; }
    if ! vvp "$exe" +vcd="$vcd" | grep -q 'RESULT: PASS'; then
        echo "${S}x${S} PING_PONG=$PP: simulation FAIL" >&2; echo "${S}x${S},$PP,failed,-,-,-,-" >> "$OUT"; fail=1; rm -f "$vcd"; continue
    fi
    res=$(python3 -I scripts/toggles.py "$vcd") || { echo "ppa_toggles.sh: toggles.py failed on $vcd" >&2; exit 1; }
    rm -f "$vcd"
    a=$(echo "$res" | sed -n 's/.*array=\([0-9]*\).*/\1/p'); o=$(echo "$res" | sed -n 's/.*other=\([0-9]*\).*/\1/p')
    t=$((a + o))
    echo "${S}x${S},$PP,$a,$o,$t,$MACS,$(awk -v t=$t -v m=$MACS 'BEGIN { printf "%.2f", t / m }')" >> "$OUT"
    echo "${S}x${S} PING_PONG=$PP: $t toggles" >&2
  done
done
column -s, -t "$OUT" 2>/dev/null || cat "$OUT"
echo "Saved: $OUT"
exit $fail