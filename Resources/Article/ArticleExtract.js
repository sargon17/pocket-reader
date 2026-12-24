function extractArticle(html, pageURL) {
  const compact = text => (text || "").replace(/[\u00ad\u200b-\u200d\u2060\ufeff]/g, "")
    .replace(/[\s\u0085]+/g, " ");
  const clean = text => compact(text).trim();
  const csp = '<meta http-equiv="Content-Security-Policy" content="default-src \'none\'; base-uri https:">';
  const doc = new DOMParser().parseFromString(csp + html, "text/html");
  doc.querySelectorAll("base").forEach(base => base.remove());
  const base = doc.createElement("base");
  base.href = pageURL;
  doc.head.append(base);
  const title = clean(doc.querySelector('meta[property="og:title"]')?.content || doc.title);
  const metadataByline = doc.querySelector('meta[name="author"]')?.content ||
    doc.querySelector('[rel="author"],.byline .author')?.textContent ||
    (doc.querySelector('meta[name="twitter:label1"]')?.content === "Written by" ?
      doc.querySelector('meta[name="twitter:data1"]')?.content : null);
  const byline = clean(metadataByline).replace(/^by\s+/i, "");
  const type = doc.querySelector('meta[property="og:type"]')?.content;
  if (doc.querySelector('meta[name="robots"][content*="noarchive" i]') &&
      doc.querySelector('meta[name="robots"][content*="noindex" i]')) return null;
  const jsonLD = [...doc.querySelectorAll('script[type="application/ld+json"]')].map(script => {
    try { return JSON.parse(script.textContent); } catch { return null; }
  });
  const restricted = entry => {
    if (Array.isArray(entry)) return entry.some(restricted);
    if (!entry || typeof entry !== "object") return false;
    return entry.isAccessibleForFree === false || entry.isAccessibleForFree === "false" ||
      restricted(entry["@graph"]) || restricted(entry.hasPart);
  };
  if (jsonLD.some(restricted)) return null;

  // Readability uses JSON-LD metadata, so keep its scripts in the detached document.
  doc.querySelectorAll('video,audio,iframe').forEach(element => {
    const wrapper = element.closest(".media-wrapper");
    if (wrapper && !wrapper.querySelector("img")) wrapper.remove();
  });
  doc.querySelectorAll('iframe,frame,object,embed,video,audio,form,nav,footer,template,button,svg,[role="navigation"],[aria-hidden="true"],.related-posts,.recommendations,.advertisement,.pagination').forEach(node => node.remove());
  const url = raw => {
    if (!raw) return null;
    try {
      const resolved = new URL(raw, pageURL);
      if (resolved.protocol !== "https:" || resolved.username || resolved.password) return null;
      resolved.hash = "";
      return resolved.href;
    } catch { return null; }
  };
  const srcset = value => {
    if (!value || value.trim().startsWith("data:")) return [];
    return value.split(/\s*,\s*/).flatMap(candidate => {
      const match = candidate.trim().match(/^(\S+)(?:\s+(\d+(?:\.\d+)?)([wx]))?$/);
      const src = match && url(match[1]);
      return src ? [{ src, size: Number(match[2] || 1), unit: match[3] }] : [];
    });
  };
  const lazyURL = img => ["data-original", "data-src", "data-lazy-src", "data-original-src", "data-url"]
    .map(attribute => url(img.getAttribute(attribute))).find(Boolean);
  doc.querySelectorAll("aside").forEach(aside => {
    if (!aside.closest('[itemprop="articleBody"],article .post-content,article .entry-content') ||
        !aside.querySelector("h2,h3,h4")) aside.remove();
  });
  const primarySources = new Set([...doc.images].map(img => lazyURL(img) || url(img.getAttribute("src"))));
  const sourcesFor = img => {
    const picture = img.closest("picture");
    const pictureSources = picture ? [...picture.querySelectorAll("source")].filter(source =>
      !source.type || /^image\/(?:avif|webp|jpeg|png|gif)$/.test(source.type)) : [];
    const primary = lazyURL(img) || url(img.getAttribute("src"));
    const allCandidates = [img, ...pictureSources].flatMap(element =>
      ["data-srcset", "data-lazy-srcset", ...(element === img && lazyURL(img) ? [] : ["srcset"])]
        .flatMap(name => srcset(element.getAttribute(name))));
    if (primary && allCandidates.some(candidate => candidate.src !== primary && primarySources.has(candidate.src))) {
      return [primary];
    }
    const candidates = allCandidates;
    const responsive = candidates.filter(candidate => candidate.unit === "w" && candidate.size >= 720)
      .sort((a, b) => a.size - b.size);
    candidates.sort((a, b) => b.size - a.size);
    return [...new Set([responsive[0]?.src, candidates[0]?.src, primary].filter(Boolean))].slice(0, 3);
  };

  const media = new Map();
  for (const [index, img] of [...doc.images].entries()) {
    if (["width", "height"].some(name => img.hasAttribute(name) && /^\d+$/.test(img.getAttribute(name)) &&
        Number(img.getAttribute(name)) <= 2)) {
      img.remove();
      continue;
    }
    const sources = sourcesFor(img);
    if (!sources.length) continue;
    const figure = img.closest("figure");
    const caption = figure?.querySelector('figcaption,[class*="caption"]') ||
      img.parentElement?.querySelector(".image-caption,[itemprop=caption]") ||
      (figure?.parentElement?.matches("header") ?
        figure.parentElement.querySelector(":scope > figcaption") : null);
    if (caption) caption.setAttribute("data-pocket-caption", "true");
    const key = String(index);
    media.set(key, {
      urls: sources,
      alt: clean(img.alt),
      caption: clean(caption ? [...caption.childNodes].map(node =>
        node.nodeType === Node.ELEMENT_NODE && /^(DIV|P|SMALL|H[1-6])$/.test(node.tagName)
          ? " " + node.textContent + " " : node.textContent).join("") : "")
    });
    img.setAttribute("data-pocket-image", key);
    img.setAttribute("src", sources[0]);
    img.removeAttribute("srcset");
  }

  const result = new Readability(doc.cloneNode(true), { maxElemsToParse: 30000, serializer: node => node }).parse();
  if (!result?.content || clean(result.textContent).length < 120) return null;
  const resultTitle = clean(result.title || title);
  const blockedTitle = /^(access denied|attention required|just a moment|request blocked|page not found|forbidden|service unavailable|too many requests|enable javascript)(\b|[!:.])/i;
  if (!resultTitle || blockedTitle.test(title) || blockedTitle.test(resultTitle)) return null;
  if (!type && /verify (that )?you are (a )?human|enable javascript and cookies to continue/i.test(clean(result.textContent).slice(0, 220))) return null;

  // Prefer a declared article body when it contains the prose Readability found.
  // Readability may discard image-only wrappers and complete captioned galleries.
  const extractedParagraphs = new Set([...result.content.querySelectorAll("p")]
    .map(node => clean(node.textContent)).filter(text => text.length >= 40));
  const body = [...doc.querySelectorAll('[itemprop="articleBody"],article .post-content,article .entry-content')].find(node => {
    const matches = [...node.querySelectorAll("p")].filter(p => extractedParagraphs.has(clean(p.textContent))).length;
    return matches >= 3 && matches >= 0.8 * extractedParagraphs.size;
  });
  const galleryMain = doc.querySelector("main");
  const galleryFigures = galleryMain ? [...galleryMain.querySelectorAll(":scope > figure, :scope > header figure")] : [];
  const gallery = galleryFigures.length >= 4 &&
    galleryFigures.filter(figure => figure.querySelector("figcaption")).length >= 4;
  let content = body || result.content;
  if (gallery) {
    content = doc.createElement("article");
    for (const child of galleryMain.children) {
      if (child.matches("header")) {
        for (const node of child.querySelectorAll("p,ul,ol,figure")) {
          if (node.tagName !== "FIGURE" && node.closest("figure")) continue;
          content.append(node.cloneNode(true));
        }
      } else if (child.matches("figure,p,ul,ol,blockquote,section,article,h1,h2,h3,h4,h5,h6,pre") ||
                 (child.matches("div") && child.querySelector("p,blockquote,h2,h3,h4"))) {
        content.append(child.cloneNode(true));
      }
    }
  }

  const blocks = [];
  const seenImages = new Set();
  let inline = [];
  const flush = (kind = "paragraph", level = 0, ordinal = null) => {
    let parts = inline;
    inline = [];
    if (!parts.length) return;
    parts = parts.map(part => ({...part, text: compact(part.text)}));
    while (parts.length && !parts[0].text.trim()) parts.shift();
    while (parts.length && !parts.at(-1).text.trim()) parts.pop();
    if (!parts.length) return;
    parts[0].text = parts[0].text.trimStart();
    parts.at(-1).text = parts.at(-1).text.trimEnd();
    for (let i = 1; i < parts.length; i++) {
      if (parts[i - 1].text.endsWith(" ")) parts[i].text = parts[i].text.trimStart();
    }
    blocks.push({ kind, level, ordinal, parts: parts.filter(part => part.text) });
  };
  const visit = (node, kind = "paragraph", level = 0, ordinal = null, bold = false, italic = false) => {
    if (node.nodeType === Node.TEXT_NODE) {
      inline.push({ text: node.nodeValue, bold, italic });
      return;
    }
    if (node.nodeType !== Node.ELEMENT_NODE) return;
    const tag = node.tagName.toLowerCase();
    if (/^(script|style|noscript|figcaption|svg|button|input|source|time)$/.test(tag) ||
        node.hidden || node.hasAttribute("data-pocket-caption")) return;
    if (tag === "img") {
      const image = media.get(node.getAttribute("data-pocket-image"));
      if (!image || seenImages.has(image.urls[0])) return;
      seenImages.add(image.urls[0]);
      flush(kind, level, ordinal);
      blocks.push({ kind: "image", ...image });
      return;
    }
    if (tag === "br") {
      inline.push({ text: " ", bold, italic });
      return;
    }
    if (tag === "ol" || tag === "ul") {
      flush(kind, level, ordinal);
      let number = Number(node.getAttribute("start") || 1);
      [...node.children].filter(child => child.tagName === "LI").forEach(child => {
        if (child.hasAttribute("value")) number = Number(child.getAttribute("value"));
        visit(child, "list", 0, tag === "ol" ? number++ : null, bold, italic);
      });
      return;
    }
    const heading = /^h([1-6])$/.exec(tag);
    if (heading && clean(node.textContent) === resultTitle) return;
    const boundary = heading || /^(article|section|aside|div|p|blockquote|li|pre|figcaption|figure|table|tr|hr)$/.test(tag);
    if (boundary) flush(kind, level, ordinal);
    const nextKind = heading ? "heading" : tag === "blockquote" ? "quote" : kind;
    const nextLevel = heading ? Number(heading[1]) : level;
    for (const child of node.childNodes) {
      visit(child, nextKind, nextLevel, ordinal, bold || /^(strong|b)$/.test(tag),
        italic || /^(em|i)$/.test(tag));
    }
    if (boundary) flush(nextKind, nextLevel, ordinal);
  };
  visit(content);
  flush();
  if (!blocks.some(block => block.kind === "paragraph" || block.kind === "quote")) return null;
  return { title: resultTitle, byline: clean(byline || result.byline), blocks };
}

// FxTwitter provides the public article as Draft.js blocks. Never interpret post text as HTML.
function extractXArticle(input, statusID) {
  let tweet;
  try { tweet = JSON.parse(input)?.tweet; } catch { return null; }
  const article = tweet?.article;
  if (tweet?.id !== statusID || !article?.title?.trim() || !Array.isArray(article.content?.blocks)) return null;

  const blocks = [];
  const seen = new Set();
  function addImage(media) {
    const url = media?.media_info?.original_img_url || media?.url;
    if (!/^https:\/\/pbs\.twimg\.com\//i.test(url) || seen.has(url)) return;
    seen.add(url);
    blocks.push({kind: "image", urls: [url]});
  }
  addImage(article.cover_media);
  const images = new Map((article.media_entities || []).map(m => [m.media_id, m]));
  const entities = new Map((article.content.entityMap || []).map(e => [String(e.key), e.value]));
  let ordinal = 0;
  for (const block of article.content.blocks) {
    if (block.type === "atomic") {
      for (const range of block.entityRanges || []) {
        const entity = entities.get(String(range.key));
        for (const item of entity?.data?.mediaItems || []) addImage(images.get(item.mediaId));
      }
      continue;
    }
    const text = block.text;
    if (typeof text !== "string" || !text.trim()) continue;
    const styles = new Uint8Array(text.length);
    for (const {offset, length, style} of block.inlineStyleRanges || []) {
      if (!Number.isInteger(offset) || !Number.isInteger(length) || offset < 0 || offset + length > text.length) continue;
      const flag = /^bold$/i.test(style) ? 1 : /^italic$/i.test(style) ? 2 : 0;
      for (let i = offset; i < offset + length; i++) styles[i] |= flag;
    }
    const parts = [];
    for (let i = 0, end; i < text.length; i = end) {
      end = i + 1;
      while (styles[end] === styles[i]) end++;
      parts.push({text: text.slice(i, end), bold: !!(styles[i] & 1), italic: !!(styles[i] & 2)});
    }
    const level = ["", "header-one", "header-two", "header-three", "header-four"].indexOf(block.type);
    ordinal = block.type === "ordered-list-item" ? ordinal + 1 : 0;
    const kind = level > 0 ? "heading" : block.type === "blockquote" ? "quote" :
      ordinal || block.type === "unordered-list-item" ? "list" : "paragraph";
    blocks.push({kind, parts, level: level > 0 ? level : null, ordinal: ordinal || null});
  }
  if (!blocks.some(block => block.parts)) return null;
  return {title: article.title.trim(), byline: tweet.author?.name || "", blocks};
}
