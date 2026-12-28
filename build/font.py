#!/usr/bin/env python3
"""Turn a .hex console font into font.h: font.py gallant.hex font.h"""
import sys

W, H = 12, 22
glyphs = {}
for line in open(sys.argv[1]):
    if line.startswith("#") or ":" not in line:
        continue
    code, bits = line.strip().split(":")
    step = len(bits) // H  # 4 hex digits per row, or 6 for double width
    wide = step > 4
    rows = [int(bits[i * step:(i + 1) * step], 16) << (32 - step * 4) for i in range(H)]
    glyphs[int(code, 16)] = (int(wide), rows)

with open(sys.argv[2], "w") as out:
    out.write(f"#define FONT_W {W}\n#define FONT_H {H}\n")
    out.write(f"static const struct {{ unsigned code, wide, row[{H}]; }} font[] = {{\n")
    for c in sorted(glyphs):
        wide, rows = glyphs[c]
        out.write("{%d,%d,{%s}},\n" % (c, wide, ",".join(f"{r}u" for r in rows)))
    out.write("};\n")
