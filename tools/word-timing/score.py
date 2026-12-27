"""Compare run.sh JSON lines with the MMS benchmark's pass/clip/seconds/word:time rows."""
import difflib
import json
import math
import statistics
import sys
from collections import defaultdict


def key(text):
    return "".join(c for c in text.lower() if c.isalnum())


def matches(source, heard):
    matcher = difflib.SequenceMatcher(None, list(map(key, source)), list(map(key, heard)), autojunk=False)
    return {i + k: j + k for i, j, size in matcher.get_matching_blocks() for k in range(size)}


def stats(samples):
    return tuple(round(t * 1000, 2) for t in
                 (statistics.median(samples), sorted(samples)[math.ceil(.95 * len(samples)) - 1]))


def report(rows, reference):
    errors = defaultdict(list)
    unmatched = total = 0
    for row in rows:
        words = row["words"]
        _, marks = reference[row["pass"], row["clip"]]
        source = matches(words, [word for word, _ in marks])
        assert len(source) == len(marks), (row["clip"], words, marks)
        apple = matches(words, row["heard"])
        for i, j in source.items():
            total += 1
            target = marks[j][1]
            estimate = row["estimated"][i]
            errors["pause"].append(abs(estimate - target))
            errors["adaptive"].append(abs(row["adaptive"][i] - target))
            if i not in apple:
                unmatched += 1
                continue
            corrected = row["apple"][apple[i]] + .080
            errors["apple"].append(abs(corrected - target))
            errors["blend"].append(abs((corrected + estimate) / 2 - target))
            errors["adaptive matched"].append(abs(row["adaptive"][i] - target))
    print("MMS words across passes", total, "without Apple match", unmatched)
    for name, values in errors.items():
        print(name, stats(values), "within 100 ms", round(100 * sum(v <= .100001 for v in values) / len(values), 1))


if __name__ == "__main__":
    reference = {}
    with open(sys.argv[1]) as f:
        for line in f:
            if line.startswith("load"):
                continue
            run, clip, seconds, *words = line.split()
            reference[int(run), int(clip)] = float(seconds), [
                (word, float(t)) for word, t in (w.rsplit(":", 1) for w in words)]
    with open(sys.argv[2]) as f:
        rows = [r for r in map(json.loads, f) if r["pass"] > 0]
    assert sorted((r["pass"], r["clip"]) for r in rows) == [(p, i) for p in range(1, 4) for i in range(20)]
    print("Median and p95 in ms")
    print("MMS", stats([reference[r["pass"], r["clip"]][0] for r in rows]))
    for field in ("total", "processing"):
        print(field, stats([r[field] for r in rows]))
    report(rows, reference)
    print("Clips 10–19")
    report([r for r in rows if r["clip"] >= 10], reference)
