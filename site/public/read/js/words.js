// The word, sentence and word-time rules of ReaderCore (Text.swift, Timing.swift, Silences.swift), in JavaScript.
// Offsets are UTF-16, as there.
const wordCharacter = /[\p{L}\p{N}]/u;
const sentenceEnd = /[.!?…]+["'”’)\]]*\s+(?=["'“‘(\[]?[\p{Lu}\p{N}])/gu;
const abbreviation = /(?:^|[\s("“‘])(?:Mr|Mrs|Ms|Dr|Prof|St|Sr|Jr|vs|etc|cf|e\.g|i\.e|No|Vol|Fig|pp?|ed|Capt|Col|Gen|Lt|Sgt|Rev|Hon|[A-Z])\.$/;

/** The start of every sentence. */
export function sentences(text) {
  const out = [0];
  for (const match of text.matchAll(sentenceEnd)) {
    if (!abbreviation.test(text.slice(Math.max(0, match.index - 8), match.index + 1))) out.push(match.index + match[0].length);
  }
  return out;
}

/** Splits at spaces, after dashes between words, and inside long compounds. "—" alone joins the word before it. */
export function tokens(text) {
  const out = [];
  const add = (start, end) => {
    if (!wordCharacter.test(text.slice(start, end)) && out.length) out.at(-1).end = end;
    else out.push({ start, end });
  };
  for (const { 0: word, index } of text.matchAll(/\S+/g)) {
    let start = 0;
    for (let i = 0; i < word.length; i++) {
      if ("—–".includes(word[i]) || (word.length > 14 && "-/".includes(word[i]) && i - start >= 3)) {
        add(index + start, index + i + 1);
        start = i + 1;
      }
    }
    if (start < word.length) add(index + start, index + word.length);
  }
  return out.map(token => ({ ...token, text: text.slice(token.start, token.end) }));
}

export function pauseAfter(word) {
  const last = word.replace(/["'”’)\] ]+$/, "").at(-1) ?? "";
  return ".!?…".includes(last) && last ? "sentence" : ",;:—–".includes(last) && last ? "clause" : "none";
}

/** The letter the eye rests on in the one-word view. */
export function focusIndex(word) {
  const chars = Array.from(word), first = chars.findIndex(c => wordCharacter.test(c));
  if (first < 0) return 0;
  const length = chars.findLastIndex(c => wordCharacter.test(c)) - first + 1;
  return first + (length < 2 ? 0 : length < 6 ? 1 : length < 10 ? 2 : length < 14 ? 3 : 4);
}

/** Pieces for the voice: whole sentences up to `limit` characters, the first two up to `first`: sound starts soon, and at 2× it does not run dry. */
export function chunks(text, from = 0, limit = 180, first = limit) {
  const ends = [...sentences(text).filter(at => at > from), text.length], out = [];
  let start = from;
  while (start < text.length) {
    const max = out.length > 1 ? limit : first;
    let end = ends.findLast(at => at > start && at - start <= max);
    if (!end) {
      const window = text.slice(start, start + max), marks = [...window.matchAll(/[;:,—–](?=\s)/g)];
      const mark = marks.at(-1)?.index ?? 0, sentence = ends.find(at => at > start);
      end = mark > max / 4 ? start + mark + 1 : window.lastIndexOf(" ") > 0 ? start + window.lastIndexOf(" ") : start + max;
      if (sentence - start <= max * 1.2) end = sentence; // no tiny rest
    }
    if (text.slice(start, end).trim()) out.push({ start, end });
    start = end;
  }
  return out;
}

const short = new Set(("the a an of to in and or but is was as at by for on it his her he she with from that had be i you my").split(" "));

/** How long a word takes to say, relative to the others. */
function spokenLength(word) {
  const letters = word.toLowerCase().replace(/[^\p{L}'’]/gu, "");
  const syllables = letters.replace(/e$/, "").match(/[aeiouy]+/g)?.length ?? 0;
  const digits = word.match(/\p{N}/gu)?.length ?? 0;
  const sounds = 1 + 1.2 * Math.max(syllables, digits ? 0 : 1) + 0.7 * letters.length + 4 * digits;
  return short.has(letters) ? sounds * 0.75 : sounds;
}

/** The quiet parts of speech, in seconds. */
export function silences(samples, rate = 24000) {
  const frame = rate / 100, level = [];
  for (let at = 0; at + frame <= samples.length; at += frame) {
    let sum = 0;
    for (let i = at; i < at + frame; i++) sum += samples[i] ** 2;
    level.push(Math.sqrt(sum / frame));
  }
  if (!level.length) return [];
  const limit = [...level].sort((a, b) => a - b)[Math.floor(level.length * 0.9)] * 0.05, quiet = [];
  for (let i = 0, j; i < level.length; i = Math.max(j, i + 1)) {
    for (j = i; j < level.length && level[j] < limit;) j++;
    if (j - i < 3) continue;
    const last = quiet.at(-1);
    if (last && i / 100 - last.end <= 0.09) last.end = j / 100;
    else quiet.push({ start: i / 100, end: j / 100 });
  }
  return quiet.filter(span => span.end - span.start >= 0.08);
}

/** The start of every word, in seconds: words share the speech by length, and silences pin the words after them. */
export function wordStarts(words, duration, pauses) {
  let from = 0, to = duration;
  const inner = [];
  for (const p of pauses) {
    if (p.start < 0.05) from = p.end;
    else if (p.end > duration - 0.05) to = p.start;
    else inner.push(p);
  }
  const lengths = words.map(spokenLength), out = [];
  for (const { word, span } of [...match(words, lengths, inner, from, to), { word: words.length, span: { start: to, end: to } }]) {
    const part = lengths.slice(out.length, word);
    const scale = Math.max(span.start - from, 0) / Math.max(part.reduce((a, b) => a + b, 0), 1);
    for (const length of part) { out.push(from); from += length * scale; }
    from = span.end;
  }
  return out;
}

/** Pairs silences with the gaps between words, in order, at the lowest cost (WordTimes.match). */
function match(words, lengths, pauses, from, to) {
  if (!pauses.length || words.length < 2) return [];
  const silence = pauses.reduce((sum, p) => sum + p.end - p.start, 0);
  const perUnit = Math.max(to - from - silence, 0.1) / lengths.reduce((a, b) => a + b, 0);
  let spoken = 0, quiet = 0;
  const before = lengths.slice(0, -1).map(length => (spoken += length) * perUnit);
  const heard = pauses.map(p => { const at = p.start - from - quiet; quiet += p.end - p.start; return at; });
  const marks = words.slice(0, -1).map(pauseAfter);
  const cost = pauses.concat(0).map(() => Array(marks.length + 1).fill(0)), step = cost.map(row => [...row]);
  for (let p = 0; p <= pauses.length; p++) {
    for (let g = 0; g <= marks.length; g++) {
      if (p + g === 0) continue;
      const ways = [];
      if (g) ways.push([cost[p][g - 1] + { sentence: 0.8, clause: 0.15, none: 0 }[marks[g - 1]], "gap"]);
      if (p) ways.push([cost[p - 1][g] + 0.6 * Math.min(1, (pauses[p - 1].end - pauses[p - 1].start) / 0.4), "pause"]);
      if (p && g) ways.push([cost[p - 1][g - 1] + Math.abs(before[g - 1] - heard[p - 1]) + (marks[g - 1] === "none" ? 0.4 : 0), "pair"]);
      [cost[p][g], step[p][g]] = ways.reduce((a, b) => b[0] < a[0] ? b : a);
    }
  }
  const out = [];
  for (let p = pauses.length, g = marks.length; p + g > 0;) {
    const way = step[p][g];
    if (way === "pair") out.push({ word: g, span: pauses[p - 1] });
    if (way !== "gap") p--;
    if (way !== "pause") g--;
  }
  return out.reverse();
}
