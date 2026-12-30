// The address of an article in the reader: /read/ and then the article's own address without https://.
// Used by the page and by the server.

/** The link without the parts that only track who shared it. */
export function cleanLink(link) {
  const url = new URL(link), onX = /^((www|mobile)\.)?(x|twitter)\.com$/.test(url.hostname);
  url.hash = "";
  const kept = url.search.slice(1).split("&").filter(part => part && !/^(utm_\w+|fbclid|gclid|igshid|mc_cid|mc_eid)(=|$)/i.test(part) && !(onX && /^(s|t|ref_\w+)(=|$)/.test(part)));
  url.search = kept.join("&");
  return url.href;
}

export function readerPath(link) {
  const clean = cleanLink(link), rest = clean.replace(/^https:\/\//, "");
  // Browsers and Cloudflare may tidy these on the way, so they travel as a parameter.
  if (/\/\/|\\|%2e|%2f|%5c/i.test(rest.split("?")[0]) || !/^[^/?]+\.[^/?]+\//.test(rest)) return "/read/?url=" + encodeURIComponent(clean);
  return "/read/" + rest;
}

/** The article an address of the reader asks for, or null. A whole link after /read/ works too. */
export function askedLink(address) {
  const { pathname, search, searchParams } = new URL(address);
  if (/^\/read\/?$/.test(pathname)) return searchParams.get("url");
  const rest = pathname.replace(/^\/read\//, "").replace(/^https?:\/+/i, "");
  return /^[^/]+\.[^/]+/.test(rest) ? "https://" + rest + search : null;
}

/** The id of a post on X, whose articles come from FxTwitter as in the apps. */
export function xStatus(url) {
  if (!/^((www|mobile)\.)?(x|twitter)\.com$/.test(url.hostname)) return null;
  return /^\/(?:[^/]+|i\/web)\/status\/(\d{1,20})$/.exec(url.pathname)?.[1] ?? null;
}

export const xPost = id => `https://api.fxtwitter.com/status/${id}`;
