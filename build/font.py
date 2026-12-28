#!/usr/bin/env python3
"""Turn a 12x24 BDF font into font.h: font.py spleen-12x24.bdf font.h"""
import sys

W, H = 12, 24
glyphs, ascent, code, box, rows = {}, 0, -1, None, None
for line in open(sys.argv[1], encoding="latin-1"):
    word = line.split()
    if not word:
        continue
    if word[0] == "FONT_ASCENT":
        ascent = int(word[1])
    elif word[0] == "ENCODING":
        code = int(word[1])
    elif word[0] == "BBX":
        box = [int(x) for x in word[1:5]]
    elif word[0] == "BITMAP":
        rows = []
    elif word[0] == "ENDCHAR":
        w, h, x, y = box
        cell = [0] * H
        for i, bits in enumerate(rows):
            line_no = ascent - y - h + i
            if 0 <= line_no < H:
                # left-align in 16 bits
                cell[line_no] = (int(bits, 16) << 16 >> len(bits) * 4 >> max(x, 0)) & 0xFFFF
        if code >= 0:
            glyphs[code] = cell
        rows = None
    elif rows is not None:
        rows.append(word[0])

with open(sys.argv[2], "w") as out:
    out.write(f"#define FONT_W {W}\n#define FONT_H {H}\n")
    out.write(f"static const struct {{ unsigned code; unsigned short row[{H}]; }} font[] = {{\n")
    for c in sorted(glyphs):
        out.write("{%d,{%s}},\n" % (c, ",".join(map(str, glyphs[c]))))
    out.write("};\n")
