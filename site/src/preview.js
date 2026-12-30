// What a shared link shows in a chat: the article's title and text, and a picture drawn from its title.
import widths from "./card/widths.js";

const NAMED = { amp: "&", lt: "<", gt: ">", quot: '"', apos: "'", nbsp: " ", ndash: "–", mdash: "—", lsquo: "‘", rsquo: "’", ldquo: "“", rdquo: "”", hellip: "…" };
const plain = (text, limit) => {
  const clean = (text ?? "").replace(/&(?:#x([\da-f]{1,6})|#(\d{1,7})|(\w+));/gi, (all, hex, number, name) => {
    const code = hex ? parseInt(hex, 16) : Number(number);
    return name ? NAMED[name.toLowerCase()] ?? all : code > 0 && code <= 0x10ffff ? String.fromCodePoint(code) : "";
  }).replace(/[\p{Cc}\p{Zs}\s]+/gu, " ").replace(/\p{Cf}/gu, "").trim();
  return clean.length > limit ? clean.slice(0, limit).replace(/\s+\S*$/, "") + "…" : clean;
};
const siteName = address => new URL(address).hostname.replace(/^www\./, "");

/** The title, author, summary and picture that a page gives for itself. */
export function pagePreview(html, address) {
  const meta = {};
  for (const [tag] of html.replace(/<!--[\s\S]*?-->/g, "").matchAll(/<meta\s(?:[^>"']|"[^"]*"|'[^']*')*>/gi)) {
    const values = {};
    for (const [, name, double, single, bare] of tag.matchAll(/([\w:-]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+))/g)) values[name.toLowerCase()] = double ?? single ?? bare;
    const key = (values.property ?? values.name)?.toLowerCase();
    if (key && values.content) meta[key] ??= values.content;
  }
  let title = plain(meta["og:title"] ?? meta["twitter:title"] ?? /<title[^>]*>([\s\S]*?)<\/title>/i.exec(html)?.[1], 200);
  if (!title) return null;
  // "Lighthouse - Wikipedia" on wikipedia.org: the site is named beside the title already.
  const [, start, end] = /^(.+?)\s+[-|–—·]\s+([^|–—·]+)$/.exec(title) ?? [], letters = text => text.toLowerCase().replace(/[^\p{L}\p{N}]/gu, "");
  if (end && (letters(end) === letters(plain(meta["og:site_name"], 100)) || letters(siteName(address)).includes(letters(end)))) title = start;
  title = title.replace(/^(.{4,}?)\s+\|\s.*$/, "$1"); // "Web Vitals | Articles": sections of the site
  const author = plain(meta.author, 60), image = plain(meta["og:image"] ?? meta["twitter:image"], 2000);
  return { title, author: /^https?:|@/.test(author) ? "" : author, site: siteName(address),
    summary: plain(meta["og:description"] ?? meta.description, 200), image: URL.canParse(image, address) ? new URL(image, address).href : "" };
}

/** The same for an article on X, from FxTwitter's answer. */
export function xPreview(json) {
  const tweet = JSON.parse(json)?.tweet, article = tweet?.article;
  if (!article?.title?.trim()) return null;
  return { title: plain(article.title, 200), author: plain(tweet.author?.name, 60), site: "x.com",
    summary: plain(article.preview_text, 200), image: article.cover_media?.media_info?.original_img_url ?? "" };
}

const escaped = text => text.replace(/[&<>"']/g, c => `&#${c.charCodeAt(0)};`);

/** The reader's page with the article's preview in its head. */
export function withPreview(html, preview, address, image) {
  const summary = ["Listen in your browser.", preview.summary].filter(Boolean).join(" ");
  const set = { "og:type": "article", "og:title": preview.title, "og:description": summary, description: summary, "og:image": image.url };
  const page = html.replace(/<title>.*?<\/title>/, () => `<title>${escaped(preview.title)}</title>`)
    .replace(/(<meta (?:property|name)="([\w:]+)" content=")[^"]*/g, (all, start, name) => name in set ? start + escaped(set[name]) : all);
  const more = { "og:url": address, "og:site_name": "Pocket Reader", "og:image:alt": preview.title, ...(image.drawn && { "og:image:width": "1200", "og:image:height": "630" }) };
  return page.replace("</head>", () => Object.entries(more).map(([name, value]) => `  <meta property="${name}" content="${escaped(value)}">\n`).join("") + "</head>");
}

const WIDTH = 1200, HEIGHT = 630, COLUMN = 570; // Teams and others cut the picture to the square in its middle.
const clean = text => text.replace(/[\p{Extended_Pictographic}\u{1f1e6}-\u{1f1ff}\u{1f3fb}-\u{1f3ff}\ufe0f\u200d]/gu, "").replace(/\s+/g, " ").trim();
const measure = (text, face) => Array.from(text).reduce((sum, c) => sum + (widths[face][c] ?? 0.6), 0);

/** Whether the card's font has every letter of the title. */
export const canDraw = title => !!clean(title) && Array.from(clean(title)).every(c => c in widths.bold);

const shorten = (text, face, room) => {
  if (measure(text, face) <= room) return text;
  while (text && measure(text + "…", face) > room) text = text.slice(0, -1);
  return text.trimEnd() + "…";
};
function wrap(words, room) {
  const lines = [];
  for (const word of words) {
    const longer = lines.length ? [...lines.at(-1), word] : null;
    if (longer && measure(longer.join(" "), "bold") <= room) lines[lines.length - 1] = longer; else lines.push([word]);
  }
  return lines;
}

/** The picture: the title, one word in the reader's accent colour, over the sound of it. */
export function cardSvg({ title, author, site }) {
  const words = clean(title).split(" ");
  let size = 84, lines;
  for (;; size -= 4) {
    lines = wrap(words, COLUMN / size);
    const fits = lines.length * size * 1.1 <= 345 && lines.every(line => measure(line.join(" "), "bold") <= COLUMN / size);
    if (fits || size === 40) break;
  }
  const most = Math.floor(345 / (size * 1.1));
  if (lines.length > most) { lines = lines.slice(0, most); lines.at(-1).push("…"); }
  lines = lines.map(line => line.map(word => shorten(word, "bold", COLUMN / size)));
  // Even lines: as narrow as the same number of lines allows.
  if (lines.length > 1 && lines.length <= most) {
    const all = lines.flat();
    for (let room = COLUMN / size; room > 3; room -= 0.25) {
      const tighter = wrap(all, room);
      if (tighter.length > lines.length || tighter.some(line => measure(line.join(" "), "bold") > room)) break;
      lines = tighter;
    }
  }
  const accent = lines.flat().reduce((best, word) => word.length > best.length ? word : best, "");
  let marked = false;
  const top = 278 - lines.length * size * 1.1 / 2;
  const text = lines.map((line, row) => `<text x="600" y="${(top + size * (0.9 + row * 1.1)).toFixed(1)}">` + line.map(word => {
    if (marked || word !== accent) return escaped(word);
    marked = true;
    return `<tspan fill="#f2743d">${escaped(word)}</tspan>`;
  }).join(" ") + "</text>").join("");
  const whole = clean([author, site].filter(Boolean).join(" · "));
  const from = shorten(measure(whole, "medium") <= COLUMN / 26 ? whole : site, "medium", COLUMN / 26);

  // A waveform of its own for each title.
  let seed = Array.from(title).reduce((hash, c) => Math.imul(hash ^ c.codePointAt(0), 16777619) >>> 0, 2166136261);
  let bars = "";
  for (let x = 12; x < WIDTH; x += 18) {
    seed = Math.imul(seed ^ (seed >>> 15), 2246822519) + 0x9e3779b9 >>> 0;
    if (Math.abs(x - 600) < 62) continue;
    const height = 10 + 62 * (seed / 2 ** 32) * (0.55 + 0.45 * Math.sin(x / 47 + seed % 3));
    bars += `<rect x="${x - 4}" y="${(540 - height / 2).toFixed(1)}" width="8" height="${height.toFixed(1)}" rx="4" fill="${x < 600 ? "#f2743d" : "#4a4a48"}"/>`;
  }
  return `<svg xmlns="http://www.w3.org/2000/svg" width="${WIDTH}" height="${HEIGHT}"><rect width="${WIDTH}" height="${HEIGHT}" fill="#111"/>` +
    `<g font-family="Card" text-anchor="middle"><text x="600" y="70" font-size="26" font-weight="500" fill="#9a9a95">${escaped(from)}</text>` +
    `<g font-size="${size}" font-weight="700" fill="#f2f2ef">${text}</g></g>${bars}` +
    `<circle cx="600" cy="540" r="44" fill="#f2f2ef"/><path d="M588 521.500a3 3 0 0 1 4.600-2.500l27 18.500a3 3 0 0 1 0 5l-27 18.500a3 3 0 0 1-4.600-2.500Z" fill="#111"/></svg>`;
}
