#!/usr/bin/env python3
"""Draw the Gigvanta logo files from one set of numbers.

The mark is two forward-facing chevrons on a 512 grid (see the brand spec,
docs/superpowers/specs/2026-12-04-gigvanta-brand-design.md, "Logo"). The
wordmark "gigvanta." is set in Space Grotesk Bold and converted to outlines,
so the SVGs need no font.

usage (from the repo root): python3 assets/icons/make_brand.py
needs: pip install fonttools; rsvg-convert, ImageMagick (convert), png2icns
writes: assets/icons/gigvanta.svg, gigvanta-mark.svg, gigvanta-wordmark.svg,
        gigvanta-wordmark-light.svg, gigvanta.png, gigvanta.ico, gigvanta.icns,
        website/img/logo.svg, website/img/apple-touch-icon.png,
        installer/header.bmp, installer/welcome.bmp
"""
import os
import subprocess
import tempfile

from fontTools.pens.svgPathPen import SVGPathPen
from fontTools.pens.transformPen import TransformPen
from fontTools.ttLib import TTFont

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
ICONS = os.path.join(ROOT, "assets", "icons")
FONT = os.path.join(ROOT, "assets", "fonts", "SpaceGrotesk-Bold.ttf")
BODY_FONT = os.path.join(ROOT, "assets", "fonts", "Inter-Medium.ttf")

INK = "#111310"
LIME = "#C5F653"
PAPER = "#F5F5EF"
TEXT_DARK = "#F2F3EC"     # wordmark on dark
OLIVE = "#4A6400"         # the wordmark's period on light backgrounds

# --- The mark ---------------------------------------------------------------
# Two 45-degree arrowheads with vertical cut ends: a small one nested in the
# mouth of a larger one ("start small, go further"). T is the horizontal
# stroke of both (T / sqrt 2 measured square to an arm), H1 and H2 their half
# heights, G the horizontal gap between their parallel edges. The pair is
# centred on the 512 grid with a 4 px optical nudge to the right.
T, H1, H2, G = 66, 86, 132, 30
H = H2                                      # half height of the whole mark
WIDTH = 2 * T + H1 + G                      # 248
X0 = (512 - WIDTH) / 2 + 4
X2 = X0 + T + H1 + G - H2                   # left edge of the large chevron
CY = 256


def chevron(x, h):
    pts = [(x, CY - h), (x + T, CY - h), (x + T + h, CY), (x + T, CY + h), (x, CY + h), (x + h, CY)]
    return "M" + " L".join(f"{px:g} {py:g}" for px, py in pts) + " Z"


CHEVRONS = chevron(X0, H1) + " " + chevron(X2, H2)


def tile_svg(rx=112, inset=16):
    size = 512 - 2 * inset
    return (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 512 512" width="512" height="512">\n'
            f'  <rect x="{inset}" y="{inset}" width="{size}" height="{size}" rx="{rx}" fill="{INK}"/>\n'
            f'  <path d="{CHEVRONS}" fill="{LIME}"/>\n'
            f'</svg>\n')


def small_svg():
    """Tile for 16-32 px: full-bleed with a tighter radius and the chevrons
    scaled up 1.18x about the centre, so the gap between them survives the
    down-sampling."""
    k = 1.18
    return (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 512 512" width="512" height="512">\n'
            f'  <rect width="512" height="512" rx="96" fill="{INK}"/>\n'
            f'  <path d="{CHEVRONS}" fill="{LIME}" '
            f'transform="translate({256 * (1 - k):g} {256 * (1 - k):g}) scale({k})"/>\n'
            f'</svg>\n')


def square_svg():
    """Full-bleed square for platforms that round the corners themselves."""
    return (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 512 512" width="512" height="512">\n'
            f'  <rect width="512" height="512" fill="{INK}"/>\n'
            f'  <path d="{CHEVRONS}" fill="{LIME}"/>\n'
            f'</svg>\n')


def mark_svg(color=LIME):
    """The chevrons alone, cropped to their own box (292 x 236)."""
    x0, y0 = X0, CY - H
    return (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="{x0:g} {y0:g} {WIDTH} {2 * H}" '
            f'width="{WIDTH}" height="{2 * H}">\n'
            f'  <path d="{CHEVRONS}" fill="{color}"/>\n'
            f'</svg>\n')


# --- The wordmark -------------------------------------------------------------
TRACKING = -0.02   # em


def wordmark_paths(text="gigvanta.", size=100.0, font_path=FONT, tracking=TRACKING):
    """[(path, is_period)] in a y-down box `size` px tall at the cap height,
    plus the total width and the box height."""
    font = TTFont(font_path)
    cmap = font.getBestCmap()
    gs = font.getGlyphSet()
    upm = font["head"].unitsPerEm
    asc = font["hhea"].ascent
    desc = -font["hhea"].descent
    scale = size / upm
    x = 0.0
    out = []
    for ch in text:
        name = cmap[ord(ch)]
        pen = SVGPathPen(gs)
        # y-up font units -> y-down SVG, baseline at `asc`.
        tp = TransformPen(pen, (scale, 0, 0, -scale, x, asc * scale))
        gs[name].draw(tp)
        out.append((pen.getCommands(), ch == "."))
        x += (gs[name].width + tracking * upm) * scale
    x -= tracking * upm * scale
    return out, x, (asc + desc) * scale


def wordmark_svg(fg, dot):
    paths, w, h = wordmark_paths()
    body = "".join(f'  <path d="{d}" fill="{dot if p else fg}"/>\n' for d, p in paths)
    return (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {w:.1f} {h:.1f}" '
            f'width="{w:.1f}" height="{h:.1f}">\n{body}</svg>\n')


# --- Output -----------------------------------------------------------------
def write(path, text):
    with open(path, "w") as f:
        f.write(text)
    print(os.path.relpath(path, ROOT))


def rsvg(svg_path, png_path, size, height=None):
    args = ["rsvg-convert", "-w", str(size), "-h", str(height or size), svg_path, "-o", png_path]
    subprocess.run(args, check=True)


def main():
    app_svg = os.path.join(ICONS, "gigvanta.svg")
    write(app_svg, tile_svg())
    write(os.path.join(ICONS, "gigvanta-mark.svg"), mark_svg())
    write(os.path.join(ICONS, "gigvanta-wordmark.svg"), wordmark_svg(TEXT_DARK, LIME))
    write(os.path.join(ICONS, "gigvanta-wordmark-light.svg"), wordmark_svg(INK, OLIVE))
    write(os.path.join(ROOT, "website", "img", "logo.svg"), tile_svg())

    with tempfile.TemporaryDirectory() as tmp:
        sq = os.path.join(tmp, "square.svg")
        write_tmp = lambda p, t: open(p, "w").write(t)
        write_tmp(sq, square_svg())

        rsvg(app_svg, os.path.join(ICONS, "gigvanta.png"), 256)
        print("assets/icons/gigvanta.png")
        rsvg(sq, os.path.join(ROOT, "website", "img", "apple-touch-icon.png"), 180)
        print("website/img/apple-touch-icon.png")

        small = os.path.join(tmp, "small.svg")
        write_tmp(small, small_svg())
        pngs = []
        for s in (16, 24, 32, 48, 64, 128, 256):
            p = os.path.join(tmp, f"ico{s}.png")
            rsvg(small if s <= 32 else app_svg, p, s)
            pngs.append(p)
        subprocess.run(["convert", *pngs, os.path.join(ICONS, "gigvanta.ico")], check=True)
        print("assets/icons/gigvanta.ico")

        # macOS: the same tile inside the 1024 grid's 824 px safe area.
        mac = os.path.join(tmp, "mac.svg")
        inset = round(512 * 100 / 1024)
        write_tmp(mac, tile_svg(rx=round((512 - 2 * inset) * 0.2237), inset=inset))
        icns = []
        for s in (16, 32, 48, 128, 256, 512, 1024):
            p = os.path.join(tmp, f"mac{s}.png")
            rsvg(small if s <= 32 else mac, p, s)
            icns.append(p)
        subprocess.run(["png2icns", os.path.join(ICONS, "gigvanta.icns"), *icns],
                       check=True, stdout=subprocess.DEVNULL)
        print("assets/icons/gigvanta.icns")

        installer_bitmaps(tmp)


def installer_bitmaps(tmp):
    """NSIS MUI2 bitmaps, 24-bit BMP3: header 150x57, welcome/finish 164x314."""
    inst = os.path.join(ROOT, "installer")
    paths, w, h = wordmark_paths(size=100)

    def lockup(wm_height, fg, dot):
        s = wm_height / h
        body = "".join(f'<path d="{d}" fill="{dot if p else fg}"/>' for d, p in paths)
        return f'<g transform="scale({s:.4f})">{body}</g>', w * s

    # Header: paper, mark tile at the left, wordmark beside it.
    wm, wmw = lockup(22, INK, OLIVE)
    header = (f'<svg xmlns="http://www.w3.org/2000/svg" width="150" height="57" viewBox="0 0 150 57">'
              f'<rect width="150" height="57" fill="#FFFFFF"/>'
              f'<g transform="translate(12 14.5) scale({28 / 512:.5f})">'
              f'<rect x="16" y="16" width="480" height="480" rx="112" fill="{INK}"/>'
              f'<path d="{CHEVRONS}" fill="{LIME}"/></g>'
              f'<g transform="translate(46 17)">{wm}</g></svg>')
    # Welcome: ink panel, big lime chevrons bleeding off the right edge,
    # wordmark and slogan at the bottom left.
    wm2, _ = lockup(26, TEXT_DARK, LIME)
    sp, _, _ = wordmark_paths("Start small. Go further.", 11, BODY_FONT, 0)
    slogan = "".join(f'<path d="{d}" fill="#ABB1A4"/>' for d, _ in sp)
    welcome = (f'<svg xmlns="http://www.w3.org/2000/svg" width="164" height="314" viewBox="0 0 164 314">'
               f'<rect width="164" height="314" fill="{INK}"/>'
               f'<g transform="translate(22 40) scale(0.62)"><path d="{CHEVRONS}" fill="{LIME}" '
               f'transform="translate({-X0:g} {-(CY - H):g})"/></g>'
               f'<g transform="translate(22 232)">{wm2}</g>'
               f'<g transform="translate(22 268)">{slogan}</g></svg>')
    for name, svg, size in (("header", header, (150, 57)), ("welcome", welcome, (164, 314))):
        src = os.path.join(tmp, name + ".svg")
        png = os.path.join(tmp, name + ".png")
        open(src, "w").write(svg)
        rsvg(src, png, *size)
        out = os.path.join(inst, name + ".bmp")
        subprocess.run(["convert", png, "-background", "white", "-alpha", "remove", "-alpha", "off",
                        "-type", "TrueColor", "BMP3:" + out], check=True)
        print(os.path.relpath(out, ROOT))


if __name__ == "__main__":
    main()
