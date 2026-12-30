// SentencePiece unigram encoding, as `proc_.Encode` in third_party/PocketTTS.cpp: the split with the best total score.
export function makeTokenizer(pieces) {
  const ids = new Map(), bytes = new Map();
  let longest = 0, lowest = 0;
  pieces.forEach(([piece, score], id) => {
    if (score === undefined) {
      const byte = /^<0x([0-9A-F]{2})>$/.exec(piece);
      if (byte) bytes.set(parseInt(byte[1], 16), id);
      return;
    }
    ids.set(piece, { id, score });
    longest = Math.max(longest, piece.length);
    lowest = Math.min(lowest, score);
  });
  const unknown = lowest - 10;
  const utf8 = new TextEncoder();

  return function encode(text) {
    const s = ("▁" + text).replaceAll(" ", "▁");
    const best = [{ score: 0 }]; // best[i]: the best way to reach position i
    for (let i = 0; i < s.length; i++) {
      if (!best[i]) continue; // inside a surrogate pair
      const reach = (end, score, id) => {
        if (!best[end] || score > best[end].score) best[end] = { score, from: i, id };
      };
      const char = s.codePointAt(i) > 0xffff ? 2 : 1;
      if (!ids.has(s.slice(i, i + char))) reach(i + char, best[i].score + unknown, -1);
      for (let end = i + 1; end <= Math.min(s.length, i + longest); end++) {
        const piece = ids.get(s.slice(i, end));
        if (piece) reach(end, best[i].score + piece.score, piece.id);
      }
    }
    const out = [];
    for (let end = s.length; end > 0; end = best[end].from) {
      const { from, id } = best[end];
      if (id >= 0) out.push(id);
      else out.push(...[...utf8.encode(s.slice(from, end))].reverse().map(byte => bytes.get(byte)));
    }
    return out.reverse();
  };
}
