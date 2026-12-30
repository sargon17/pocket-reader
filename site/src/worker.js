// The one part of the web reader that needs a server: browsers may not read other sites' pages.
// Everything else on the site is a static file, and speech is generated in the visitor's browser.
const PAGE_BYTES = 4_000_000, IMAGE_BYTES = 8_000_000, REDIRECTS = 5;
const PAGE_TYPES = ["text/html", "application/xhtml+xml"];
const IMAGE_TYPES = ["image/jpeg", "image/png", "image/gif", "image/webp", "image/avif"];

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

async function load(address, types, ownHost) {
  let url = publicAddress(address);
  const signal = AbortSignal.timeout(15_000);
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

// Other people's bytes on our address: never run or shown as a page.
const guarded = headers => ({
  "Content-Security-Policy": "default-src 'none'; sandbox", "X-Content-Type-Options": "nosniff",
  "Cross-Origin-Resource-Policy": "same-origin", ...headers
});

export default {
  async fetch(request, env) {
    const { pathname, searchParams, hostname } = new URL(request.url);
    try {
      if (request.method !== "GET") throw new Refusal(405, "method");
      // Only our own page may use this, so it is no open proxy for other sites.
      if (request.headers.get("Sec-Fetch-Site") !== "same-origin") throw new Refusal(403, "origin");
      const visitor = request.headers.get("CF-Connecting-IP") ?? "local";
      if (env.LIMIT && !(await env.LIMIT.limit({ key: visitor })).success) throw new Refusal(429, "busy");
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
