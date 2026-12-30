// Speech made ahead or on demand by our own computer, a piece of text at a time. A piece is stored under a hash of its text,
// so the sound always matches the words on the page, whoever asked for it first.
const VOICE = "michael-1"; // change it when the voice or the encoding changes
const LONGEST = 300, MOST = { pieces: 1500, characters: 150_000 };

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
const sound = (audio, starts) => new Response(audio, { headers: {
  "Content-Type": "audio/mp4", "Cache-Control": "private, max-age=86400", "X-Content-Type-Options": "nosniff", "X-Starts": starts
} });

/** One piece: { text, quiet, urgency } in, sound out, with the start of each word in X-Starts. */
export async function speech(request, env) {
  const piece = await checked(await request.json().catch(() => null));
  if (!piece) return Response.json({ error: "text" }, { status: 400 });
  const kept = await env.SPEECH.get(piece.key);
  if (kept) return sound(kept.body, kept.customMetadata.starts);
  const { audio, starts, error } = await room(env).speak(piece);
  return error ? Response.json({ error }, { status: 503 }) : sound(audio, starts);
}

/** A whole article, made in the background: a list of pieces. */
export async function prepare(request, env) {
  const list = await request.json().catch(() => null);
  if (!Array.isArray(list) || list.length > MOST.pieces || list.reduce((sum, piece) => sum + (piece?.text?.length ?? 0), 0) > MOST.characters) {
    return Response.json({ error: "text" }, { status: 400 });
  }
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
