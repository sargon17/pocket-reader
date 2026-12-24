#!/usr/bin/env python3
"""The states of the window as JSON files: fixtures.py OUTDIR COVER.
One base state (fixture.json) and a small RFC 7386 merge patch for each."""
import copy, json, pathlib, sys

credits = ("Voices by the Kokoro project, licensed under Apache 2.0.\n\nSpeech engine built on ONNX Runtime and espeak-ng.\n\n"
           "Covers and text belong to their authors.\n\n" + "More credits and notices. " * 30)
R = lambda **k: {"reader": k}
PATCHES = {
    "reading": {}, "playing": R(playing=True), "nosidebar": {"sidebarShown": False}, "scrolled": R(follows=False),
    "loading": R(loaded=False, loading=True), "notice": R(notice="This voice isn’t installed. Pick another one in Options."),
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
    "home": {"selection": None, "reader": None}, "home-nosidebar": {"selection": None, "reader": None, "sidebarShown": False},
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

out, cover = pathlib.Path(sys.argv[1]), sys.argv[2]
out.mkdir(parents=True, exist_ok=True)
base = json.loads((pathlib.Path(__file__).parent / "fixture.json").read_text())
for name, patch in PATCHES.items():
    text = json.dumps(merge(copy.deepcopy(base), patch), ensure_ascii=False).replace("@COVER@", cover)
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
