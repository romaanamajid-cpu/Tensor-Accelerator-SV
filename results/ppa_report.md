Workload: 32x32x32 int8 matmul (32768 MACs), K_DEPTH 16, ECP5-45F, 100 MHz target, placer seeds 3.

**Table 1 - area and clock (Yosys + nextpnr, native tools)**

| Design | LUT4 | FF | Mult | LUT RAM | Fmax median (min-max) MHz | 100 MHz met |
|---|---:|---:|---:|---:|---:|---:|
| 1x1 PP=0 | 83 | 74 | 1 | 4 | 105.3 (103.2-106.4) | 3/3 |
| 1x1 PP=1 | 102 | 75 | 1 | 8 | 100.4 (94.5-101.0) | 2/3 |
| 2x2 PP=0 | 138 | 247 | 4 | 8 | 107.8 (99.0-108.2) | 2/3 |
| 2x2 PP=1 | 171 | 248 | 4 | 16 | 106.0 (105.7-106.0) | 3/3 |
| 4x4 PP=0 | 486 | 942 | 16 | 16 | 103.1 (99.3-103.4) | 2/3 |
| 4x4 PP=1 | 556 | 943 | 16 | 32 | 103.0 (100.8-104.7) | 3/3 |
| 8x8 PP=0 | 2093 | 3743 | 64 | 32 | 81.6 (79.8-83.6) | 0/3 |
| 8x8 PP=1 | 2217 | 3744 | 64 | 64 | 79.6 (78.8-81.7) | 0/3 |

**Table 2 - the workload on each design point**

| Design | Cycles | Util % | Time us | MMAC/s | Speedup vs 1x1 | LUT4 vs 1x1 | MMAC/s per kLUT4 | MMAC/s per mult | Toggles per MAC |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 1x1 PP=0 | 70656 | 46.4 | 670.8 | 49 | 1.0x | 1.0x | 589 | 48.8 | 188.4 |
| 1x1 PP=1 | 39952 | 82.0 | 398.0 | 82 | 1.7x | 1.2x | 807 | 82.3 | 189.0 |
| 2x2 PP=0 | 18944 | 43.2 | 175.8 | 186 | 3.8x | 1.7x | 1351 | 46.6 | 134.5 |
| 2x2 PP=1 | 11280 | 72.6 | 106.4 | 308 | 6.3x | 2.1x | 1801 | 77.0 | 134.6 |
| 4x4 PP=0 | 5376 | 38.1 | 52.1 | 629 | 12.9x | 5.9x | 1294 | 39.3 | 111.0 |
| 4x4 PP=1 | 3472 | 59.0 | 33.7 | 972 | 19.9x | 6.7x | 1748 | 60.7 | 111.0 |
| 8x8 PP=0 | 1664 | 30.8 | 20.4 | 1608 | 32.9x | 25.2x | 768 | 25.1 | 100.0 |
| 8x8 PP=1 | 1200 | 42.7 | 15.1 | 2175 | 44.5x | 26.7x | 981 | 34.0 | 100.0 |

**Table 3 - software reference (plain C, one thread, this Mac)**

| Variant | Time us | MMAC/s | vs best FPGA point |
|---|---:|---:|---:|
| C ijk | 6.87 | 4773 | CPU 2x faster than 8x8 PP=1 |
| C ikj | 2.58 | 12690 | CPU 6x faster than 8x8 PP=1 |

**Limits.** Cycles are exact (simulation, checked against closed-form formulas). Fmax is from nextpnr on an ECP5 model with no board: out-of-context core, one clock, no I/O timing, and it moves by a few MHz with the seed and tool version (hence the median and the range). Time = cycles / median Fmax, so it uses the achieved clock even where the 100 MHz target is missed. Area is what Yosys maps, not a placed-and-measured board. Toggles per MAC is a relative switching-activity proxy from zero-delay RTL simulation (no clock tree, glitches, wire capacitance or buffer-RAM contents): it is NOT power, and no power was measured. The software row is a GHz CPU with caches and is context only; no area or power comparison with it is made. No hardware run.
