// Speech made ahead or on demand by our own computer, a piece of text at a time. A piece is stored under a hash of its text,
// so the sound always matches the words on the page, whoever asked for it first.
const VOICE = "michael-1"; // change it when the voice or the encoding changes
const LONGEST = 300, MOST = { pieces: 1500, characters: 150_000 };
const LARGEST = 1_500_000; // bytes of a piece from a browser: 30 s

/** A piece as the page sent it, checked, with its key; null when it is not one. */
export async function checked(piece) {
  const { text, quiet = 0, urgency = 5 } = piece ?? {};
  if (typeof text !== "string" || !text.trim() || text.length > LONGEST || !(quiet >= 0 && quiet <= 1)) return null;
  const hash = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(`${VOICE}|${quiet}|${text}`));
  const key = Array.from(new Uint8Array(hash), byte => byte.toString(16).padStart(2, "0")).join("");
  return { key, text, quiet, urgency: Math.min(9, Math.max(0, Math.trunc(urgency) || 0)) };
}

export const keep = (env, key, audio, starts) => env.SPEECH.put(key, audio, { httpMetadata: { contentType: "audio/mp4" }, customMetadata: { starts } });

const room = env => env.SPEAKER.get(env.SPEAKER.idFromName("speaker"));
const sound = (audio, starts, type = "audio/mp4") => new Response(audio, { headers: {
  "Content-Type": type, "Cache-Control": "private, max-age=86400", "X-Content-Type-Options": "nosniff", "X-Starts": starts
} });
// Without our own computer (wrangler.preview.jsonc) the first listener's browser makes a piece, and we keep it for the others.

/** One piece: { text, quiet, urgency } in, sound out, with the start of each word in X-Starts. With `saved`, only one that is kept. */
export async function speech(request, env, context) {
  const asked = await request.json().catch(() => null), piece = await checked(asked);
  if (!piece) return Response.json({ error: "text" }, { status: 400 });
  const kept = await env.SPEECH.get(piece.key);
  if (kept) return sound(kept.body, kept.customMetadata.starts, kept.httpMetadata?.contentType);
  if (asked.saved) return Response.json({ error: "missing" }, { status: 404 });
  if (!env.SPEAKER) return Response.json({ error: "away" }, { status: 503 });
  const { audio, starts, error } = await room(env).speak(piece);
  if (audio && env.BROWSERS_SAVE) context?.waitUntil(keep(env, piece.key, audio, starts)); // the computer may belong to another site
  return error ? Response.json({ error }, { status: 503 }) : sound(audio, starts);
}

/** Which of a list of pieces are kept, as a string of 0 and 1, and whether browsers may add the others. */
export async function saved(request, env) {
  const list = await request.json().catch(() => null);
  if (!Array.isArray(list) || list.length > 400) return Response.json({ error: "text" }, { status: 400 });
  if (!env.BROWSERS_SAVE) return Response.json({ saves: false, kept: "" });
  const kept = await Promise.all(list.map(async one => { const piece = await checked(one); return piece && await env.SPEECH.head(piece.key) ? "1" : "0"; }));
  return Response.json({ saves: true, kept: kept.join("") });
}

/** Why a browser could not make speech: for our log. The page sends no text of the article. */
export async function trouble(request, env) {
  if (env.BROWSERS_SAVE) console.warn("trouble", (await request.text()).slice(0, 1500), request.headers.get("User-Agent"));
  return new Response(null, { status: 204 });
}

/** A piece a listener's browser made: a form with `piece`, `starts` and `audio`, a WAV file. The first one stays. */
export async function save(request, env) {
  if (!env.BROWSERS_SAVE) return Response.json({ error: "path" }, { status: 404 });
  if (!(Number(request.headers.get("Content-Length")) <= LARGEST + 10_000)) return Response.json({ error: "size" }, { status: 413 });
  const form = await request.formData().catch(() => null), audio = form?.get("audio"), starts = form?.get("starts");
  const piece = await checked(await new Response(form?.get("piece")).json().catch(() => null));
  if (!piece || typeof starts !== "string" || !/^\d+(\.\d+)?(,\d+(\.\d+)?){0,299}$/.test(starts) || typeof audio !== "object" || audio.size > LARGEST) {
    return Response.json({ error: "piece" }, { status: 400 });
  }
  const bytes = await audio.arrayBuffer(), mark = new TextDecoder("latin1").decode(bytes.slice(0, 12));
  if (!/^RIFF[^]{4}WAVE$/.test(mark)) return Response.json({ error: "audio" }, { status: 400 });
  if (!await env.SPEECH.head(piece.key)) await env.SPEECH.put(piece.key, bytes, { httpMetadata: { contentType: "audio/wav" }, customMetadata: { starts } });
  return new Response(null, { status: 204 });
}

/** A whole article, made in the background: a list of pieces. */
export async function prepare(request, env) {
  const list = await request.json().catch(() => null);
  if (!Array.isArray(list) || list.length > MOST.pieces || list.reduce((sum, piece) => sum + (piece?.text?.length ?? 0), 0) > MOST.characters) {
    return Response.json({ error: "text" }, { status: 400 });
  }
  if (!env.SPEAKER) return new Response(null, { status: 202 });
  const pieces = await Promise.all(list.map(checked));
  await room(env).prepare(pieces.filter(Boolean));
  return new Response(null, { status: 202 });
}

/** The computer with the voice connects here, and shows that it is ours. */
export async function connect(request, env) {
  const digest = async text => new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text)));
  const [given, ours] = await Promise.all([digest(request.headers.get("Authorization") ?? ""), digest("Bearer " + env.SPEAKER_KEY)]);
  if (!env.SPEAKER_KEY || given.some((byte, i) => byte !== ours[i])) return Response.json({ error: "key" }, { status: 403 });
  if (request.headers.get("Upgrade") !== "websocket") return Response.json({ error: "upgrade" }, { status: 426 });
  return room(env).fetch(request);
}
