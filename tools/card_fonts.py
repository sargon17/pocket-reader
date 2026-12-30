"""Makes the fonts of the web reader's share picture: two small cuts of Inter, and the width of each letter.

  curl -LO "https://github.com/google/fonts/raw/main/ofl/inter/Inter%5Bopsz%2Cwght%5D.ttf"
  uv run --no-project --with fonttools python tools/card_fonts.py "Inter[opsz,wght].ttf" site/src/card
"""
import json
import sys
from pathlib import Path

from fontTools import subset
from fontTools.ttLib import TTFont
from fontTools.varLib.instancer import instantiateVariableFont

# Latin, Greek and Cyrillic, with common punctuation. A title with other letters gets no card (preview.js).
CHARACTERS = [*range(0x20, 0x7F), *range(0xA0, 0x180), *range(0x218, 0x21C), *range(0x391, 0x3CA), *range(0x400, 0x460), 0x490, 0x491,
              *range(0x2010, 0x2016), *range(0x2018, 0x2023), 0x2026, 0x2032, 0x2033, 0x2039, 0x203A, 0x20AC, 0x2122, 0x2190, 0x2192,
              0x2212, 0x2248, 0x2260, 0x2264, 0x2265]

source, out = sys.argv[1], Path(sys.argv[2])
widths = {}
for name, weight, size in (("bold", 700, 32), ("medium", 500, 20)):
    font = instantiateVariableFont(TTFont(source), {"wght": weight, "opsz": size})
    options = subset.Options(layout_features=["kern"], hinting=False)
    cut = subset.Subsetter(options)
    cut.populate(unicodes=CHARACTERS)
    cut.subset(font)
    for record in font["name"].names:
        if record.nameID in (1, 16):
            record.string = "Card"
    font["OS/2"].usWeightClass = weight
    font.save(out / f"{name}.ttf")
    em = font["head"].unitsPerEm
    widths[name] = {chr(code): round(font["hmtx"][glyph][0] / em, 3) for code, glyph in sorted(font.getBestCmap().items())}
(out / "widths.js").write_text("// Made by tools/card_fonts.py: the width of each letter, in ems.\nexport default " + json.dumps(widths, ensure_ascii=False) + ";\n")
