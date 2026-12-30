// The parts of the web reader that need a server: browsers may not read other sites' pages, and chat apps
// read a link's preview from the page without running it. Everything else on the site is a static file,
// and speech is generated in the visitor's browser.
import { askedLink, cleanLink, readerPath } from "../public/read/js/links.js";
import { canDraw, cardSvg, pagePreview, withPreview, xPreview } from "./preview.js";
import { connect, prepare, speech } from "./speech.js";

const PAGE_BYTES = 4_000_000, IMAGE_BYTES = 8_000_000, REDIRECTS = 5;
const PAGE_TYPES = ["text/html", "application/xhtml+xml"];
const IMAGE_TYPES = ["image/jpeg", "image/png", "image/gif", "image/webp", "image/avif"];

// Apps that make link previews. iMessage is one of them: it loads the page in a browser, and calls itself Facebook and Twitterbot.
const PREVIEWERS = /bot|facebook|preview|crawl|spider|slack|whatsapp|telegram|skype|teams|discord|linkedin|embed/i;

class Refusal extends Error {
  constructor(status, code) { super(code); this.status = status; }
}

/** The same rule as ArticleNetwork.swift: public https addresses with a host name, on the usual port. */
export function publicAddress(raw, base) {
  let url;
  try { url = new URL(raw, base); } catch { throw new Refusal(400, "address"); }
  const host = url.hostname.toLowerCase();
  if (url.protocol !== "https:" || url.username || url.password || url.port || url.href.length > 8192 ||
      !/^([a-z0-9-]+\.)+[a-z][a-z0-9-]*$/.test(host) ||
      /\.(localhost|local|internal|invalid|test|onion|home\.arpa)$/.test(host)) throw new Refusal(400, "address");
  return url;
}

/** The id of a post on X, whose articles come from FxTwitter as in the apps. */
export function xStatus(url) {
  if (!/^((www|mobile)\.)?(x|twitter)\.com$/.test(url.hostname)) return null;
  return /^\/(?:[^/]+|i\/web)\/status\/(\d{1,20})$/.exec(url.pathname)?.[1] ?? null;
}

async function load(address, types, ownHost, wait = 15_000) {
  let url = publicAddress(address);
  const signal = AbortSignal.timeout(wait);
  for (let hop = 0; hop < REDIRECTS; hop++) {
    if (url.hostname === ownHost) throw new Refusal(400, "address");
    let response;
    try {
      response = await fetch(url, { redirect: "manual", signal, headers: { "User-Agent": "PocketReader/1.0", Accept: types.join(", ") } });
    } catch (error) {
      throw new Refusal(502, error.name === "TimeoutError" ? "timeout" : "download");
    }
    const next = response.status >= 300 && response.status < 400 && response.headers.get("Location");
    if (next) {
      await response.body?.cancel();
      url = publicAddress(next, url);
      continue;
    }
    const type = response.headers.get("Content-Type") ?? "";
    if (!response.ok || !response.body || !types.includes(type.split(";")[0].trim().toLowerCase())) {
      await response.body?.cancel();
      throw new Refusal(502, response.ok ? "type" : "refused");
    }
    return { url, type, body: response.body };
  }
  throw new Refusal(502, "download");
}

/** Reads the whole body, so a page over the limit is an error and not half an article. */
async function read(body, limit) {
  const parts = [];
  let size = 0;
  try {
    for await (const part of body) {
      if ((size += part.byteLength) > limit) throw new Refusal(413, "size");
      parts.push(part);
    }
  } catch (error) {
    throw error instanceof Refusal ? error : new Refusal(502, "download");
  }
  return new Blob(parts);
}

/** The page's head, which is where its title is. The rest is not downloaded. */
async function readHead(body, type) {
  const parts = [];
  let size = 0;
  for await (const part of body) {
    parts.push(part);
    if ((size += part.byteLength) > 600_000 || new TextDecoder("latin1").decode(part).includes("</head>")) break;
  }
  const bytes = await new Blob(parts).arrayBuffer(), named = /charset=["']?([\w-]+)/i;
  const charset = named.exec(type)?.[1] ?? named.exec(new TextDecoder("latin1").decode(bytes.slice(0, 4096)))?.[1];
  try { return new TextDecoder(charset ?? "utf-8").decode(bytes); } catch { return new TextDecoder().decode(bytes); }
}

/** Keeps an answer for a while, near the visitor. */
async function cached(key, seconds, context, make) {
  const cache = globalThis.caches?.default, address = "https://cache.invalid/" + encodeURIComponent(key);
  const kept = await cache?.match(address);
  if (kept) return kept;
  const response = await make();
  if (cache && response.ok) {
    const copy = new Response(response.clone().body, response);
    copy.headers.set("Cache-Control", `public, max-age=${seconds}`);
    context.waitUntil(cache.put(address, copy));
  }
  return response;
}

async function findPreview(link, ownHost, context) {
  const response = await cached("preview 1 " + link, 86_400, context, async () => {
    const id = xStatus(publicAddress(link));
    if (id) {
      const post = await load(`https://api.fxtwitter.com/status/${id}`, ["application/json"], ownHost, 6000);
      return Response.json(xPreview(await (await read(post.body, PAGE_BYTES)).text()));
    }
    const page = await load(link, PAGE_TYPES, ownHost, 6000);
    return Response.json(pagePreview(await readHead(page.body, page.type), page.url));
  });
  return response.json();
}

/** The reader's page. For an article it carries that article's title and picture, for the apps the link is shared in. */
async function readerPage(request, env, context) {
  const url = new URL(request.url), asked = askedLink(url);
  if (!asked && !/^\/read\/?$/.test(url.pathname)) return env.ASSETS.fetch(request);
  const page = await env.ASSETS.fetch(new Request(new URL("/read/", url)));
  // A person's browser needs no preview, and should not wait for one.
  const person = request.headers.get("Sec-Fetch-Mode") === "navigate" && !PREVIEWERS.test(request.headers.get("User-Agent") ?? "");
  if (!asked || !page.ok || person) return page;
  try {
    const link = cleanLink(publicAddress(asked).href);
    await allow(request, env);
    const preview = await findPreview(link, url.hostname, context);
    if (!preview) return page;
    const drawn = canDraw(preview.title);
    const image = drawn ? `${url.origin}/read/api/card?url=${encodeURIComponent(link)}` : /^https:/.test(preview.image) ? preview.image : `${url.origin}/assets/og.png`;
    const headers = new Headers(page.headers);
    for (const name of ["ETag", "Content-Length"]) headers.delete(name);
    return new Response(withPreview(await page.text(), preview, url.origin + readerPath(link), { url: image, drawn }), { headers });
  } catch (error) { // The page itself says what is wrong with the link.
    if (!(error instanceof Refusal)) console.error(error);
    return page.bodyUsed ? env.ASSETS.fetch(new Request(new URL("/read/", url))) : page;
  }
}

/** The picture for a shared link. Chat apps ask for it, so it is open to everyone, but it only ever shows an article's own title. */
async function card(request, env, context) {
  const url = new URL(request.url), link = cleanLink(publicAddress(url.searchParams.get("url") ?? "").href);
  await allow(request, env);
  try {
    return await cached("card 1 " + link, 604_800, context, async () => {
      const preview = await findPreview(link, url.hostname, context);
      if (!preview || !canDraw(preview.title)) throw new Refusal(404, "title");
      const { draw } = await import("./draw.js");
      return new Response(await draw(cardSvg(preview)), { headers: { "Content-Type": "image/png", "Cache-Control": "public, max-age=604800", "X-Content-Type-Options": "nosniff" } });
    });
  } catch (error) {
    if (!(error instanceof Refusal)) console.error(error);
    return Response.redirect(url.origin + "/assets/og.png", 302);
  }
}

async function allow(request, env) {
  const visitor = request.headers.get("CF-Connecting-IP") ?? "local";
  if (env.LIMIT && !(await env.LIMIT.limit({ key: visitor })).success) throw new Refusal(429, "busy");
}

// Other people's bytes on our address: never run or shown as a page.
const guarded = headers => ({
  "Content-Security-Policy": "default-src 'none'; sandbox", "X-Content-Type-Options": "nosniff",
  "Cross-Origin-Resource-Policy": "same-origin", ...headers
});

export default {
  async fetch(request, env, context) {
    const { pathname, searchParams, hostname } = new URL(request.url);
    if (!pathname.startsWith("/read/api/")) return readerPage(request, env, context);
    try {
      if (pathname === "/read/api/card" && ["GET", "HEAD"].includes(request.method)) return await card(request, env, context);
      if (pathname === "/read/api/speaker") return await connect(request, env);
      const speaks = { "/read/api/speech": speech, "/read/api/prepare": prepare }[pathname];
      if (request.method !== (speaks ? "POST" : "GET")) throw new Refusal(405, "method");
      // Only our own page may use this, so it is no open proxy for other sites.
      if (request.headers.get("Sec-Fetch-Site") !== "same-origin") throw new Refusal(403, "origin");
      await allow(request, env);
      if (speaks) return await speaks(request, env);
      const address = searchParams.get("url") ?? "";

      if (pathname === "/read/api/article") {
        const id = xStatus(publicAddress(address));
        const page = id ? await load(`https://api.fxtwitter.com/status/${id}`, ["application/json"], hostname)
          : await load(address, PAGE_TYPES, hostname);
        return new Response(await read(page.body, PAGE_BYTES), { headers: guarded({
          "Content-Type": "application/octet-stream", "Cache-Control": "private, max-age=600",
          "X-Source-Url": id ? `https://x.com/i/status/${id}` : page.url.href, "X-Source-Type": page.type.replace(/[^\x20-\x7e]/g, ""),
          ...(id && { "X-Status-Id": id })
        }) });
      }
      if (pathname === "/read/api/image") {
        const image = await load(address, IMAGE_TYPES, hostname);
        return new Response(await read(image.body, IMAGE_BYTES), { headers: guarded({
          "Content-Type": image.type, "Cache-Control": "private, max-age=86400"
        }) });
      }
      throw new Refusal(404, "path");
    } catch (error) {
      if (!(error instanceof Refusal)) console.error(error);
      return Response.json({ error: error instanceof Refusal ? error.message : "server" }, { status: error.status ?? 500 });
    }
  }
};
