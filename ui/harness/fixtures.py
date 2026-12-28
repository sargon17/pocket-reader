#!/usr/bin/env python3
"""The states of the window as JSON files: fixtures.py OUTDIR COVER STAGE.
One base state (fixture.json) and a small RFC 7386 merge patch for each."""
import copy, json, pathlib, struct, sys, zlib

credits = ("Voices by the Kokoro project, licensed under Apache 2.0.\n\nSpeech engine built on ONNX Runtime and espeak-ng.\n\n"
           "Covers and text belong to their authors.\n\n" + "More credits and notices. " * 30)
R = lambda **k: {"reader": k}
N = lambda **k: [{"value": v, "label": l.replace("_", " ")} for l, v in k.items()]
article = lambda id, title, publisher, line, hue, number, picture=None: {
    "id": id, "article": True, "title": title, "author": None, "detail": line, "line": line, "publisher": publisher, "number": f"№ {number:02}",
    "hue": hue, "picture": picture, "progress": .37 if "read" in line else 0}
ARTICLES = [
    article("P1", "How to Do Great Work", "paulgraham.com", "Unread · 58 min", .001, 6),
    article("P2", "The Whale and the Reactor: What We Owe to the Machines We Build", "The Atlantic", "37% read · 5 min left", .002, 5, "@PHOTO@"),
    article("P3", "Bread", "Wikipedia", "Finished · 9 min", .003, 4),
    article("P4", "An Extraordinarily Long Headline That Somebody Wrote to Win a Search Engine Rather Than a Reader", "a-very-long-host-name.example.org", "Unread · 3 min", .004, 3, "@PHOTO@"),
    article("P5", "Small Web", "example.com", "Unread · 1 min", .001, 2),
]
HOME = {"section": "books", "counts": ["Reading 1", "Up next 3", "Finished 1"], "filters": ["All", "Unread", "Reading", "Finished"], "filter": 0, "queue": []}
QUEUE = [{"id": "Q1", "host": "example.com", "note": "Getting the article…"},
         {"id": "Q2", "host": "nytimes.com", "note": "This page needs a login, so its text can’t be read.", "failed": True}]
bar = lambda letter, minutes, current=False, picked=False: {"letter": letter, "minutes": minutes, "current": current, "picked": picked}
STATS = {
    "minutes": "42", "minutesLabel": "minutes today", "facts": N(pages_today="18", days_in_a_row="6", longest="21"),
    "heat": [0 if (i * 7) % 5 < 2 else (i * 13) % 5 for i in range(179)] + [5] * 3, "today": 178, "picked": -1, "dayLine": "Click a day",
    "periods": ["Week", "Month", "Year"], "period": 0, "canBack": True, "canForward": False, "range": "21–27 Jul", "line": "34 min a day", "dots": True,
    "bars": [bar("M", 12), bar("T", 0), bar("W", 61), bar("T", 33), bar("F", 42, True), bar("S", 0), bar("S", 0)],
    "totals": N(time="2 h 28 min", pages="71", days_read="4 of 5"), "texts": N(**{"Pride_and_Prejudice": "1 h 50 min", "Bread": "38 min"}), "textsEmpty": "Nothing read in this week.",
    "all": N(time="31 h", pages="902", books_finished="3", pages_an_hour="29")}
THEMES = {"themes": ["Auto", "Light", "Paper", "Dark"], "theme": 0}
opts = lambda chosen, *labels, **k: [{"label": l, "chosen": i == chosen, **{n: v[i] for n, v in k.items()}} for i, l in enumerate(labels)]
PANEL = R(panel=THEMES | {"section": 0, "entries": [{"label": l, "value": v} for l, v in (("Show", "Page"), ("Voice", "Michael"), ("Speed", "1.5×"), ("Text", "New York, 19"))]})
VOICE = R(panel=THEMES | {"section": 2, "title": "Voice", "tabs": ["Blue", "Pocket"], "tab": 1, "line": "AI voices that work offline.", "status": "Get Michael · 88 MB", "action": True,
    "groups": [{"options": opts(3, "Off", "Heart", "Bella", "Michael", "Emma", "George", "Nicole", "Alice", "Lewis", "Samantha",
                                mark=["", "", "", "download", "busy", "download", "", "", "", ""])}]})
TEXT = R(panel=THEMES | {"section": 4, "title": "Text", "groups": [
    {"title": "Font", "options": opts(0, "New York", "Iowan", "Charter", "Georgia", "Palatino", "SF Pro", font=["newYork", "iowan", "charter", "georgia", "palatino", "sans"])},
    {"title": "Size", "options": opts(2, *"15 17 19 21 24 28 32".split())},
    {"title": "Line spacing", "options": opts(1, "Tight", "Normal", "Loose")}, {"title": "Margins", "options": opts(1, "Narrow", "Normal", "Wide")}]})
PATCHES = {
    "panel": PANEL, "panel-voice": VOICE, "panel-text": TEXT,
    "panel-speed": R(panel=THEMES | {"section": 3, "title": "Speed", "groups": [{"options": opts(2, "0.75×", "1×", "1.5×", "1.75×", "2×", "2.5×", "3×")}]}),
    "reading": {}, "playing": R(playing=True), "nosidebar": {"sidebarShown": False}, "scrolled": R(follows=False),
    "loading": R(loaded=False, loading=True), "notice": R(notice="This voice isn’t installed. Pick another one in Voice."),
    "word": R(look="word", playing=True),
    "longword": R(look="word", word="incomprehensibilities", before="incom", letter="p", after="rehensibilities"),
    "cover-paused": R(look="cover"), "cover-playing": R(look="cover", playing=True),
    "cover-plain": R(look="cover", playing=True, cover=None, title="The Extraordinarily Long Title of a Treatise on the Natural History of Everything"),
    "contents": R(contents={"open": True}), "contents-empty": R(contents={"open": True, "chapters": []}),
    "long": {"selection": "B", "reader": {
        "title": "The Extraordinarily Long Title of a Treatise on the Natural History of Everything Under the Sun and Moon",
        "subtitle": "An Exceedingly Long Chapter Name That Goes On and On", "pageLabel": "Page 5,058 of 12,489",
        "timeLeft": "12 h 10 min left", "speed": "1.25×", "cover": None}},
    "credits": {"credits": credits}, "drop": {"dropTarget": True}, "importing": {"importing": True},
    "home": {"selection": None, "reader": None, "home": HOME}, "home-nosidebar": {"selection": None, "reader": None, "home": HOME, "sidebarShown": False},
    "home-queue": {"selection": None, "reader": None, "home": HOME | {"queueLine": "1 article failed", "queueFailed": True}},
    "home-sync": {"selection": None, "reader": None, "home": HOME, "sync": "on"}, "home-sync-alert": {"selection": None, "reader": None, "home": HOME, "sync": "alert"},
    "articles": {"selection": None, "reader": None, "items": ARTICLES, "home": HOME | {"section": "articles", "queue": QUEUE}},
    "articles-empty": {"selection": None, "reader": None, "home": HOME | {"section": "articles", "empty": "Share a web article, or paste its link."}},
    "stats": {"selection": None, "reader": None, "home": HOME | {"section": "stats", "stats": STATS}},
    "stats-month": {"selection": None, "reader": None, "home": HOME | {"section": "stats", "stats": STATS | {
        "period": 1, "dots": False, "picked": 170, "dayLine": "Tuesday 19 July · 33 min · 14 pages", "canForward": True,
        "bars": [bar(str(i + 1) if i % 7 == 0 else "", (i * 17) % 50, i == 26, i == 9) for i in range(31)]}}},
    "stats-empty": {"selection": None, "reader": None, "home": HOME | {"section": "stats", "stats": {
        "minutes": "0", "minutesLabel": "minutes today", "facts": N(pages_today="0", days_in_a_row="0", longest="0"), "empty": "Read or listen for a minute, and your days appear here."}}},
    "missing-images": R(missingImages=True), "fetching-images": R(missingImages=True, fetchingImages=True),
    "empty": {"items": [], "selection": None, "reader": None},
    # Only for the harness.
    "held": {"chromeHeld": True, "reader": {"playing": True}},
    "playing-contents": R(playing=True, contents={"open": True}),
    "contents-60": R(contents={"open": True, "chapters": [
        {"title": f"Chapter {i}", "page": str(i * 9), "level": 0, "current": i == 50} for i in range(60)]}),
    "library-200": {"items": [{"id": f"L{i}", "title": f"Book number {i}", "author": "Somebody", "detail": f"{i % 100}% · 3 h left",
                               "progress": (i % 100) / 100, "cover": None} for i in range(200)]},
}

def merge(target, patch):
    if not isinstance(patch, dict): return patch
    target = dict(target) if isinstance(target, dict) else {}
    for k, v in patch.items():
        if v is None: target.pop(k, None)
        else: target[k] = merge(target.get(k), v)
    return target

def png(path, w, h, pixel):
    """A picture without a library: `pixel(x, y)` gives RGBA."""
    rows = b"".join(b"\0" + b"".join(bytes(pixel(x, y)) for x in range(w)) for y in range(h))
    part = lambda kind, d: struct.pack(">I", len(d)) + kind + d + struct.pack(">I", zlib.crc32(kind + d))
    path.write_bytes(b"\x89PNG\r\n\x1a\n" + part(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 6, 0, 0, 0)) + part(b"IDAT", zlib.compress(rows)) + part(b"IEND", b""))

out, cover, stage = pathlib.Path(sys.argv[1]).resolve(), sys.argv[2], sys.argv[3]
out.mkdir(parents=True, exist_ok=True)
base = json.loads((pathlib.Path(__file__).parent / "fixture.json").read_text())
for name, patch in PATCHES.items():
    text = json.dumps(merge(copy.deepcopy(base), patch), ensure_ascii=False).replace("@COVER@", cover).replace("@STAGE@", stage).replace("@PHOTO@", str(out / "photo.png"))
    (out / f"{name}.json").write_text(text)
# A book: 4,000 paragraphs of plain prose, about 1.6 MB.
prose = ("It is a truth universally acknowledged, that a single man in possession of a good fortune, must be in want of a wife. "
         "However little known the feelings or views of such a man may be on his first entering a neighbourhood, this truth is so well fixed "
         "in the minds of the surrounding families, that he is considered the rightful property of some one or other of their daughters.",
         "“My dear Mr. Bennet,” said his lady to him one day, “have you heard that Netherfield Park is let at last?”",
         "Mr. Bennet replied that he had not — and went on reading, half-hidden behind his well-thumbed newspaper.",
         "“But it is,” returned she; “for Mrs. Long has just been here, and she told me all about it.” This was invitation enough.")
(out / "book.txt").write_text("\n".join(f"{prose[i % 4]} {prose[(i * 7 + 1) % 4]} ({i})" for i in range(4000)))
rtl = ("שלום עולם, זה ספר קצר על אדם אחד ועל הבית שלו ליד הים.", "הוא קרא את Pride and Prejudice בשנת 1998, ואז כתב מכתב ארוך לאחותו.",
       "كان الرجل يقرأ كل مساء قرب النافذة، ثم يطفئ المصباح وينام.", "An English line stands between them.")
(out / "book-rtl.txt").write_text("\n".join(f"{rtl[i % 4]} {rtl[i % 4]} ({i})" for i in range(1200)))
# A text with every part the page draws, and its structure. "{b:…}" is bold, i italic, c code, u raised, l lowered; "[1]" at a word's end a note.
png(out / "photo.png", 480, 320, lambda x, y: (40 + x * 200 // 480, 90 + y * 120 // 320, 190 - x * 120 // 480, 255))
png(out / "line.png", 300, 160, lambda x, y: (20, 20, 20, 255 if x in range(4) or y in range(4) or (x * 160 // 300 - y) % 40 < 3 else 0))
PARTS = [
    ("heading", 1, 0, "A Page With Every Part"), ("body", 0, 0, "Prose with {i:italic words}, {b:bold ones}, {j:both at once}, a {c:let x = 1} in code, x{u:2} and H{l:2}O, and a note.^1 It goes on long enough to fill a second line of the column, with another note^2 inside."),
    ("heading", 2, 0, "Lists"), ("item", 1, 0, "The first point, which is long enough that it runs over to a second line and hangs beside its marker, not under it.", "•"),
    ("item", 2, 0, "A point inside a point.", "•"), ("item", 1, 0, "The second.", "•"), ("item", 1, 0, "A numbered one.", "12."),
    ("heading", 3, 0, "Quotes and code"), ("body", 0, 1, "A quote is set in from the left with a rule beside it, and it may run over more than one line of the column too."),
    ("body", 0, 2, "A quote inside the quote."), ("mono", 0, 0, "def read(text):"), ("mono", 0, 0, "    return text.split()"),
    ("body", 0, 0, "A photo stands above this paragraph.", None, "photo.png", 480, 320), ("caption", 0, 0, "A caption under the photo."),
    ("body", 0, 0, "Line art stands above this one.", None, "line.png", 300, 160), ("body", 0, 0, "A picture that is gone.", None, "gone.png", 400, 120),
    ("body", 0, 0, "A picture still to be cut.", None, "", 400, 120), ("heading", 4, 0, "The end"), ("body", 0, 0, "Plain prose once more. " * 12),
]
lines, st = [], {"blocks": [], "runs": [], "notes": [], "figures": []}
import re
BITS = {"i": 1, "b": 2, "j": 3, "c": 4, "u": 8, "l": 16}
for row, part in enumerate(PARTS):
    role, level, quote, text = part[:4]
    marker = part[4] if len(part) > 4 else None
    plain = ""
    for bit in re.split(r"(\{\w:[^}]*\}|\^\d)", text):
        if re.fullmatch(r"\^\d", bit): st["notes"].append({"row": row, "at": len(plain), "label": bit[1:]})
        elif re.fullmatch(r"\{\w:[^}]*\}", bit):
            st["runs"].append({"row": row, "at": len(plain), "len": len(bit) - 4, "style": BITS[bit[1]]})
            plain += bit[3:-1]
        else: plain += bit
    lines.append(plain)
    if (role, quote) != ("body", 0): st["blocks"].append({"row": row, "role": role, "level": level, "quote": quote, "marker": marker})
    if len(part) > 5: st["figures"].append({"row": row, "path": str(out / part[5]) if part[5] else "", "w": part[6], "h": part[7], "ready": bool(part[5])})
(out / "parts.txt").write_text("\n".join(lines))
(out / "parts-structure.json").write_text(json.dumps(st, ensure_ascii=False))
