#!/usr/bin/env python3
"""scripts/toggles.py - count signal bit-toggles in a VCD file (M10 switching-activity proxy).

Usage: python3 -I scripts/toggles.py FILE.vcd
Prints one line:  array=<n> other=<n> total=<n>

What is counted: every bit change of every signal in the VCD, once per signal (signals
that are the same net under several module names share one VCD id and are counted once).
A signal counts as "array" if any of its names lives inside a scope called u_array (the
MAC array, including its boundary ports); everything else is "other". The clock (any
signal named clk) is not counted. Changes to or from x/z are not counted.
This is a switching-activity proxy from a zero-delay RTL simulation: no glitches, no wire
capacitance, no memory contents (Icarus does not dump the operand-buffer RAM), not watts.
"""
import sys


def main(path):
    scope = []                 # stack of scope names
    info = {}                  # id -> [name, is_array, width]
    clk_ids = set()
    prev = {}                  # id -> (value, known_mask)
    tog = {}                   # id -> toggle count
    in_defs = True
    with open(path) as f:
        for line in f:
            if in_defs:
                t = line.split()
                if not t:
                    continue
                if t[0] == "$scope":
                    scope.append(t[2])
                elif t[0] == "$upscope":
                    scope.pop()
                elif t[0] == "$var":
                    width, vid, name = int(t[2]), t[3], t[4]
                    if name == "clk":
                        clk_ids.add(vid)
                    inarr = "u_array" in scope
                    if vid in info:
                        info[vid][1] = info[vid][1] or inarr
                    else:
                        info[vid] = [name, inarr, width]
                elif t[0] == "$enddefinitions":
                    in_defs = False
                continue
            c = line[0]
            if c == "#" or c == "$":
                continue
            if c in "bB":
                bits, vid = line[1:].split()
                w = info[vid][2] if vid in info else len(bits)
                lead = bits[0]
                if len(bits) < w:
                    bits = ("0" if lead in "01" else lead) * \
                        (w - len(bits)) + bits
                val = 0
                known = 0
                for ch in bits:
                    val <<= 1
                    known <<= 1
                    if ch == "1":
                        val |= 1
                        known |= 1
                    elif ch == "0":
                        known |= 1
            elif c in "01xXzZ":
                vid = line[1:].strip()
                val, known = (1, 1) if c == "1" else (
                    0, 1) if c == "0" else (0, 0)
            else:
                continue
            if vid in clk_ids or vid not in info:
                continue
            p = prev.get(vid)
            if p is not None:
                both = p[1] & known
                n = bin((p[0] ^ val) & both).count("1")
                if n:
                    tog[vid] = tog.get(vid, 0) + n
            prev[vid] = (val, known)
    arr = sum(n for v, n in tog.items() if info[v][1])
    oth = sum(n for v, n in tog.items() if not info[v][1])
    print(f"array={arr} other={oth} total={arr + oth}")


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    main(sys.argv[1])
