#!/usr/bin/env python3
"""Splits a $readmemh image (one 32-bit word per line) into one file per 4KB bank, <image>.<bank>:
    split_hex.py <image> <banks> [wide]
wide: words alternate between an even bank and the odd one after it (sram_banks, WIDE)."""
import sys
image, banks, wide = sys.argv[1], int(sys.argv[2]), "wide" in sys.argv[3:]
w = [l.split()[0] for l in open(image) if l.strip()]
if len(w) > 1024 * banks: sys.exit(f"{image}: {len(w)} words, {1024 * banks} fit")
w += ["00000000"] * (1024 * banks - len(w))
for b in range(banks):
    at = [2048 * (b // 2) + 2 * i + b % 2 if wide else 1024 * b + i for i in range(1024)]
    open(f"{image}.{b:02d}", "w").write("\n".join(w[a] for a in at) + "\n")
