#!/usr/bin/env python3
"""Make the website's fonts from the app's bundled TTFs.

The download page (website/index.html) only needs the Latin letters, so each
font is cut down to the ranges in RANGES and saved as WOFF2: about 180 KB for
all four instead of 860 KB of TTF. The page declares the same ranges as
unicode-range, so text in another script (Cyrillic names, say) falls back to
the visitor's system font instead of showing missing-glyph boxes.

usage (from the repo root): python3 assets/fonts/make_web_fonts.py
needs: pip install fonttools brotli
writes: website/fonts/<name>.woff2 for each font in FONTS
"""
import os

from fontTools import subset

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
FONTS = ["Inter-Regular", "Inter-SemiBold", "SpaceGrotesk-Medium", "SpaceGrotesk-Bold"]
# Keep in step with the unicode-range of the @font-face rules in website/index.html.
RANGES = ("U+0000-024F,U+0259,U+02B0-02FF,U+0300-036F,U+1E00-1EFF,U+2000-206F,"
          "U+20A0-20CF,U+2100-214F,U+2190-21FF,U+2200-22FF,U+25A0-27BF,U+FEFF,U+FFFD")


def main():
    for name in FONTS:
        src = os.path.join(ROOT, "assets", "fonts", name + ".ttf")
        out = os.path.join(ROOT, "website", "fonts", name + ".woff2")
        subset.main([src, "--unicodes=" + RANGES, "--layout-features=*",
                     "--flavor=woff2", "--output-file=" + out])
        print(out, os.path.getsize(out))


if __name__ == "__main__":
    main()
