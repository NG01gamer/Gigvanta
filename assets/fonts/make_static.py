#!/usr/bin/env python3
"""Cut the static font files the app bundles from the upstream variable fonts.

Qt before 6.7 cannot pick weights off a variable font's wght axis, so a
variable file registered with addApplicationFont renders every weight as its
default instance. The app therefore ships one static file per weight it uses.

Sources (SIL OFL 1.1, no Reserved Font Name declared, so derived static
instances may keep the family names):
  https://github.com/google/fonts/tree/main/ofl/inter         Inter[opsz,wght].ttf
  https://github.com/google/fonts/tree/main/ofl/spacegrotesk  SpaceGrotesk[wght].ttf

usage: python3 make_static.py "Inter[opsz,wght].ttf" "SpaceGrotesk[wght].ttf"
needs: pip install fonttools
"""
import sys
from fontTools.ttLib import TTFont
from fontTools.varLib import instancer

# Body text: 12-16 px, so Inter's text optical size (14).
INTER = [(400, "Regular"), (500, "Medium"), (600, "SemiBold"), (700, "Bold")]
# Headings, numbers, wordmark.
SPACE_GROTESK = [(500, "Medium"), (600, "SemiBold"), (700, "Bold")]


def cut(src, family, file_stem, weight, style, extra):
    font = TTFont(src)
    axes = {a.axisTag for a in font["fvar"].axes}
    loc = {"wght": weight, **extra}
    if "wdth" in axes:
        loc["wdth"] = 100
    font = instancer.instantiateVariableFont(font, {k: v for k, v in loc.items() if k in axes})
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
    inter, grotesk = sys.argv[1:3]
    for weight, style in INTER:
        cut(inter, "Inter", "Inter", weight, style, {"opsz": 14})
    for weight, style in SPACE_GROTESK:
        cut(grotesk, "Space Grotesk", "SpaceGrotesk", weight, style, {})


if __name__ == "__main__":
    main()
