// The page: opens an article from ?url=, shows it, and connects the controls to the player.
import { Player, serverPieces } from "./player.js";
import { askedLink, cleanLink, readerPath, xPost, xStatus } from "./links.js";
import { focusIndex, sentences, tokens } from "./words.js";

const $ = id => document.getElementById(id);
const SPEEDS = [1, 1.25, 1.5, 1.75, 2];
const PROBLEMS = {
  address: "That is not a link to a public web page.",
  timeout: "The website took too long to respond.",
  refused: "The website did not let us open this page.",
  type: "That link is a file, not an article.",
  size: "This page is too large to open.",
  busy: "Too many articles at once. Try again in a minute.",
  unreadable: "There is no readable article on this page. It may need a login."
};
const store = { // storage can be off
  get: key => { try { return localStorage.getItem(key); } catch { return null; } },
  set: (key, value) => { try { localStorage.setItem(key, value); } catch { /* not kept */ } }
};
const element = (tag, className, text) => {
  const node = document.createElement(tag);
  if (className) node.className = className;
  if (text) node.textContent = text;
  return node;
};

function show(id) { for (const main of ["home", "opening", "reader"]) $(main).hidden = main !== id; }

function home(problem = "", link = "") {
  show("home");
  $("link").value = link;
  $("problem").textContent = problem;
  $("link").setAttribute("aria-invalid", String(!!problem));
}

/** The link in the text: people paste a title and a link together, or a link without https. */
function findLink(text) {
  const found = /https?:\/\/\S+/i.exec(text)?.[0] ?? (/^[^\s/]+\.[^\s/]{2,}(\/\S*)?$/.test(text.trim()) ? "https://" + text.trim() : null);
  return found && URL.canParse(found) ? found.replace(/^http:/i, "https:") : null;
}

/** A post on X, asked for by this browser. FxTwitter lets every website do that, but sometimes refuses servers like ours. */
async function fetchPost(id) {
  const response = await fetch(xPost(id), { credentials: "omit", referrerPolicy: "no-referrer", signal: AbortSignal.timeout(15_000) }).catch(() => null);
  return response?.ok ? extractXArticle(await response.text(), id) : undefined;
}

async function fetchArticle(link) {
  const response = await fetch("/read/api/article?url=" + encodeURIComponent(link)).catch(() => null);
  if (!response?.ok) {
    const post = xStatus(new URL(link)), article = post ? await fetchPost(post) : undefined;
    if (article) return { ...article, source: `https://x.com/i/status/${post}`, foreign: false };
    if (article === null) throw new Error("unreadable");
    throw new Error((await response?.json().catch(() => null))?.error ?? "download");
  }
  const bytes = await response.arrayBuffer(), source = response.headers.get("X-Source-Url"), id = response.headers.get("X-Status-Id");
  const named = /charset=["']?([\w-]+)/i;
  const charset = named.exec(response.headers.get("X-Source-Type"))?.[1] ?? named.exec(new TextDecoder("latin1").decode(bytes.slice(0, 4096)))?.[1];
  let text;
  try { text = new TextDecoder(charset ?? "utf-8").decode(bytes); } catch { text = new TextDecoder().decode(bytes); }
  const article = id ? extractXArticle(text, id) : extractArticle(text, source);
  if (!article) throw new Error("unreadable");
  const language = id ? "" : /<html[^>]*\blang=["']?([a-z]+)/i.exec(text)?.[1] ?? "";
  return { ...article, source, foreign: !!language && language.toLowerCase() !== "en" };
}

/** Puts the article on the page and returns its blocks and words, each word with the elements that show it. */
function render(article) {
  const root = $("article"), words = [], blocks = [];
  const add = (kind, parts, holder) => {
    // Invisible characters are out already (ArticleExtract.js), and spaces are single.
    const text = parts.map(part => part.text).join("");
    const block = { kind, text, words: tokens(text).map(({ start, end }) => ({ start, end, block: blocks.length, nodes: [] })) };
    let at = 0;
    for (const part of parts) {
      let target = holder;
      if (part.bold) target = target.appendChild(element("strong"));
      if (part.italic) target = target.appendChild(element("em"));
      const stop = at + part.text.length;
      for (const word of block.words) {
        if (word.end <= at || word.start >= stop) continue;
        const from = Math.max(word.start, at), to = Math.min(word.end, stop);
        target.append(text.slice(at, from));
        const node = target.appendChild(element("span", "w", text.slice(from, to)));
        node.dataset.word = words.length + block.words.indexOf(word);
        word.nodes.push(node);
        at = to;
      }
      target.append(text.slice(at, stop));
      at = stop;
    }
    for (const word of block.words) { word.index = words.length; words.push(word); }
    blocks.push(block);
  };

  const header = root.appendChild(element("header"));
  add("heading", [{ text: article.title }], header.appendChild(element("h1")));
  const from = header.appendChild(element("p", "from"));
  if (article.byline) from.append(element("span", "", article.byline));
  const site = from.appendChild(element("a", "", new URL(article.source).hostname.replace(/^www\./, "")));
  Object.assign(site, { href: article.source, rel: "noopener noreferrer", target: "_blank" });
  const share = from.appendChild(element("button", "", "Copy link to listen"));
  share.type = "button";
  share.addEventListener("click", () => {
    shareLink(share);
    prepareSpeech(article, blocks); // friends will listen
  });
  if (article.foreign) header.append(element("p", "notice", "The voice speaks English only. This article seems to be in another language."));

  for (const block of article.blocks) {
    if (block.kind === "image") {
      const figure = root.appendChild(element("figure")), image = figure.appendChild(new Image());
      const sources = [...block.urls];
      const next = () => {
        const url = sources.shift();
        if (url) image.src = "/read/api/image?url=" + encodeURIComponent(url); else figure.remove();
      };
      image.loading = "lazy";
      image.alt = block.alt ?? "";
      image.addEventListener("error", next);
      next();
      if (block.caption) figure.append(element("figcaption", "", block.caption));
      continue;
    }
    if (!block.parts?.some(part => part.text.trim())) continue;
    const tag = block.kind === "heading" ? (block.level <= 2 ? "h2" : "h3") : block.kind === "quote" ? "blockquote" : "p";
    const holder = root.appendChild(element(tag, block.kind === "list" ? "item" : ""));
    if (block.kind === "list") holder.dataset.mark = block.ordinal ? block.ordinal + "." : "•";
    add(block.kind, block.parts, holder);
  }
  return { blocks, words };
}

/** The server makes the whole article ahead, in a few seconds. Without it, each piece is made when someone reaches it. */
function prepareSpeech(article, blocks) {
  if (article.foreign || article.prepared) return;
  article.prepared = true;
  const pieces = Array.from(serverPieces(blocks), ({ text, quiet }) => ({ text, quiet }));
  fetch("/read/api/prepare", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(pieces) }).catch(() => {});
}

async function shareLink(button) {
  if (navigator.share && matchMedia("(pointer: coarse)").matches) {
    return navigator.share({ title: document.title, url: location.href }).catch(() => {});
  }
  const copied = await navigator.clipboard.writeText(location.href).then(() => true, () => false);
  button.textContent = copied ? "Copied" : "Copy the address of this page";
  if (copied) setTimeout(() => { button.textContent = "Copy link to listen"; }, 2000);
}

function read(article, link) {
  document.title = article.title;
  show("reader");
  const { blocks, words } = render(article), player = new Player(blocks, words);
  player.opened.then(() => { if (player.saves) article.prepared = true; }); // then the browsers that listen make it
  const bar = $("bar"), focus = $("focus"), [before, eye, after] = focus.children;
  let shown = [], following = true, scrolling = 0;
  bar.hidden = false;

  const reveal = (behavior = "smooth") => {
    const box = words[player.word].nodes[0]?.getBoundingClientRect();
    if (!box || (box.top > innerHeight * 0.12 && box.bottom < innerHeight * 0.62)) return;
    scrolling = performance.now();
    scrollTo({ top: scrollY + box.top - innerHeight * 0.3, behavior: matchMedia("(prefers-reduced-motion: reduce)").matches ? "auto" : behavior });
  };
  const follow = on => { following = on; $("return").hidden = on || !player.wanted || !focus.hidden; };

  function showWord() {
    for (const node of shown) node.classList.remove("now");
    const word = words[player.word];
    shown = word.nodes;
    for (const node of shown) node.classList.add("now");
    if (!focus.hidden) {
      const chars = Array.from(blocks[word.block].text.slice(word.start, word.end)), at = focusIndex(chars.join(""));
      [before.textContent, eye.textContent, after.textContent] = [chars.slice(0, at).join(""), chars[at] ?? "", chars.slice(at + 1).join("")];
      // Long words shrink to fit on both sides of the focus letter.
      focus.style.fontSize = "";
      const size = parseFloat(getComputedStyle(focus).fontSize), advance = eye.getBoundingClientRect().width;
      const fit = Math.min(innerWidth * 0.36 / (at + 0.5), innerWidth * 0.56 / (chars.length - at - 0.5)) / advance;
      if (fit < 1) focus.style.fontSize = size * fit + "px";
    } else if (following) reveal();
  }

  function showState() {
    const { loading } = player;
    bar.classList.toggle("playing", player.wanted);
    bar.classList.toggle("loading", loading);
    bar.classList.toggle("waiting", player.waiting);
    bar.style.setProperty("--share", (player.share ?? 0) * 100);
    $("play").setAttribute("aria-label", player.wanted ? "Pause" : "Play");
    $("play").title = (player.wanted ? "Pause" : "Play") + " (Space)";
    $("speed").textContent = player.rate + "×";
    const status = player.state === "failed" ? (player.reason === "download" ? "The voice did not download. Press Play to try again." : "This browser could not run the voice.")
      : loading ? (player.share < 1 ? `Getting the voice, ${Math.round(player.share * 100)}%${player.size ? ` of ${Math.round(player.size / 1e6)} MB` : ""}` : "Starting the voice…") : "";
    $("status").textContent = status;
    $("status").hidden = !status;
    follow(following);
    if ("mediaSession" in navigator) navigator.mediaSession.playbackState = player.wanted ? "playing" : "paused";
  }

  const key = "place:" + link, place = Number(store.get(key));
  player.addEventListener("word", showWord);
  player.addEventListener("change", () => { showState(); store.set(key, player.word); });
  addEventListener("pagehide", () => store.set(key, player.word));

  const starts = blocks.flatMap(block => block.words.length ? sentences(block.text).map(at => block.words.find(word => word.start >= at)?.index) : []).filter(i => i !== undefined);
  const go = word => { follow(true); player.go(word); showWord(); };
  const back = () => { // this sentence, or the one before when this one has just begun
    const i = Math.max(0, starts.findLastIndex(start => start <= player.word));
    go(player.word - starts[i] > 4 ? starts[i] : starts[Math.max(0, i - 1)]);
  };
  const forward = () => go(starts.find(start => start > player.word) ?? player.word);
  const toggle = () => {
    if (!player.wanted) { follow(true); reveal(); }
    player.toggle();
    prepareSpeech(article, blocks); // then every jump is ready
  };
  const setRate = rate => { player.setRate(rate); store.set("speed", rate); };
  const oneWord = on => {
    focus.hidden = !on;
    $("one").setAttribute("aria-pressed", String(on));
    store.set("one", on ? 1 : 0);
    follow(true);
    showWord();
  };

  $("play").addEventListener("click", toggle);
  $("back").addEventListener("click", back);
  $("forward").addEventListener("click", forward);
  $("speed").addEventListener("click", () => setRate(SPEEDS[(SPEEDS.indexOf(player.rate) + 1) % SPEEDS.length]));
  $("one").addEventListener("click", () => oneWord(focus.hidden));
  $("return").addEventListener("click", () => { follow(true); reveal(); });
  $("article").addEventListener("click", event => {
    const word = event.target.closest(".w");
    if (word && getSelection().isCollapsed) go(Number(word.dataset.word));
  });
  addEventListener("keydown", event => {
    if (event.metaKey || event.ctrlKey || event.altKey) return;
    const action = { " ": toggle, ArrowLeft: back, ArrowRight: forward, w: () => oneWord(focus.hidden), Escape: () => oneWord(false) }[event.key];
    if (!action || (event.key === " " && event.target.closest("button, a"))) return;
    event.preventDefault();
    action();
  });
  // The reader scrolls away on purpose: stop pulling the page back until asked.
  for (const type of ["wheel", "touchmove"]) addEventListener(type, () => { if (performance.now() - scrolling > 100) follow(false); }, { passive: true });
  if ("mediaSession" in navigator) {
    navigator.mediaSession.metadata = new MediaMetadata({ title: article.title, artist: new URL(article.source).hostname, artwork: [{ src: "/assets/icon-512.png", sizes: "512x512" }] });
    for (const [action, run] of [["play", toggle], ["pause", toggle], ["previoustrack", back], ["nexttrack", forward]]) navigator.mediaSession.setActionHandler(action, run);
  }

  player.setRate(SPEEDS.find(rate => rate === Number(store.get("speed"))) ?? 1);
  if (place > 0 && place < words.length) { player.go(place); reveal("instant"); }
  if (store.get("one") === "1") oneWord(true); else showWord();
  player.warm();
}

async function open(link) {
  show("opening");
  try {
    read(await fetchArticle(link), link);
  } catch (error) {
    if (!(error.message in PROBLEMS) && error.message !== "download") console.error(error);
    home(PROBLEMS[error.message] ?? "The website could not be reached.", link);
  }
}

const submit = text => {
  const link = findLink(text);
  if (link) location.assign(readerPath(link));
  else home(text.trim() ? PROBLEMS.address : "", text);
};
$("form").addEventListener("submit", event => { event.preventDefault(); submit($("link").value); });
$("link").addEventListener("paste", event => {
  const text = event.clipboardData.getData("text");
  if (!$("link").value && findLink(text)) { event.preventDefault(); $("link").value = text; submit(text); }
});

const asked = askedLink(location.href), found = asked && findLink(asked), link = found && cleanLink(found);
if (link) { history.replaceState(null, "", readerPath(link)); open(link); } else { home(asked ? PROBLEMS.address : "", asked ?? ""); if (matchMedia("(pointer: fine)").matches) $("link").focus(); }
