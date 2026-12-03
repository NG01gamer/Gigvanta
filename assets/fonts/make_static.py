#!/usr/bin/env python3
"""Cut the static font files the app bundles from the upstream variable fonts.

Qt before 6.7 cannot pick weights off a variable font's wght axis, so a
variable file registered with addApplicationFont renders every weight as its
default instance. The app therefore ships one static file per weight it uses.

usage: python3 make_static.py InstrumentSans[wdth,wght].ttf BricolageGrotesque[opsz,wdth,wght].ttf
needs: pip install fonttools
"""
import sys
from fontTools.ttLib import TTFont
from fontTools.varLib import instancer

INSTRUMENT = [(400, "Regular"), (500, "Medium"), (600, "SemiBold"), (700, "Bold")]
BRICOLAGE = [(600, "SemiBold"), (700, "Bold"), (800, "ExtraBold")]


def cut(src, family, file_stem, weight, style, extra):
    font = instancer.instantiateVariableFont(TTFont(src), {"wght": weight, "wdth": 100, **extra})
    ribbi = style in ("Regular", "Bold")
    names = font["name"]
    for rec in list(names.names):
        if rec.nameID in (1, 2, 3, 4, 6, 16, 17, 21, 22, 25):
            names.removeNames(nameID=rec.nameID)
    names.setName(family if ribbi else f"{family} {style}", 1, 3, 1, 0x409)
    names.setName(style if ribbi else "Regular", 2, 3, 1, 0x409)
    names.setName(f"{family} {style};static", 3, 3, 1, 0x409)
    names.setName(f"{family} {style}", 4, 3, 1, 0x409)
    names.setName(f"{file_stem}-{style}", 6, 3, 1, 0x409)
    names.setName(family, 16, 3, 1, 0x409)
    names.setName(style, 17, 3, 1, 0x409)
    font["OS/2"].usWeightClass = weight
    if "STAT" in font:
        del font["STAT"]
    out = f"{file_stem}-{style}.ttf"
    font.save(out)
    print(out)


def main():
    instrument, bricolage = sys.argv[1:3]
    for weight, style in INSTRUMENT:
        cut(instrument, "Instrument Sans", "InstrumentSans", weight, style, {})
    # Headings run 18-40 px, so take the optical size from the middle of that.
    for weight, style in BRICOLAGE:
        cut(bricolage, "Bricolage Grotesque", "BricolageGrotesque", weight, style, {"opsz": 32})


if __name__ == "__main__":
    main()
