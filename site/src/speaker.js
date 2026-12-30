// The one place where listeners and the computer with the voice (speaker/speaker.mjs) meet. That computer keeps a
// WebSocket open to here, so it needs no open port, and a sentence reaches it at once. Any computer that speaks this
// protocol will do.
//   to it:   {"key", "text", "quiet", "urgency"}, and {"key", "urgency"} when a piece it has became more urgent
//   from it: {"key", "error"}, or bytes: length of the JSON (uint32), JSON {"key", "starts"}, the audio
import { DurableObject } from "cloudflare:workers";
import { keep } from "./speech.js";

const AT_ONCE = 200;   // pieces the computer has at a time that nobody waits for: it is fastest with many
const PREPARING = 100; // urgency of those; a listener's are 0 to 9
const MOST = { listeners: 60, all: 3000 }, WAIT = 10_000, WAIT_PREPARING = 120_000;

export class Speaker extends DurableObject {
  // In memory only. If Cloudflare restarts this object, the prepared list is lost, and pieces are made when someone listens.
  waiting = new Map(); // key: { key, text, quiet, urgency, asked: [] }
  sent = new Map();

  constructor(context, env) {
    super(context, env);
    context.setWebSocketAutoResponse(new WebSocketRequestResponsePair("ping", "pong"));
  }

  /** The computer connects. The newest connection wins. */
  async fetch() {
    const [theirs, ours] = Object.values(new WebSocketPair());
    for (const old of this.ctx.getWebSockets()) old.close(1000, "replaced");
    this.release();
    this.ctx.acceptWebSocket(ours);
    this.pump();
    return new Response(null, { status: 101, webSocket: theirs });
  }

  get voice() { return this.ctx.getWebSockets().find(socket => socket.readyState === WebSocket.OPEN); }

  /** Makes one piece for someone who listens. Answers { audio, starts }, or { error }. */
  async speak(piece) {
    if (!this.voice) return { error: "away" };
    const job = this.sent.get(piece.key) ?? this.waiting.get(piece.key);
    if (!job && [...this.waiting.values(), ...this.sent.values()].filter(other => other.urgency < PREPARING).length >= MOST.listeners) return { error: "full" };
    return new Promise(done => {
      const mine = job ?? { ...piece, asked: [] };
      if (!job) this.waiting.set(piece.key, mine);
      mine.asked.push(done);
      if (piece.urgency < mine.urgency) {
        mine.urgency = piece.urgency;
        if (this.sent.has(piece.key)) this.voice.send(JSON.stringify({ key: piece.key, urgency: piece.urgency }));
      }
      this.limit(mine, WAIT);
      this.pump();
    });
  }

  /** Makes a whole article ahead, when it is shared. */
  prepare(pieces) {
    if (!this.voice) return;
    for (const [i, piece] of pieces.entries()) {
      if (this.waiting.size >= MOST.all) break;
      if (!this.waiting.has(piece.key) && !this.sent.has(piece.key)) this.waiting.set(piece.key, { ...piece, urgency: PREPARING + i, asked: [] });
    }
    this.pump();
  }

  limit(job, time) {
    clearTimeout(job.timer);
    job.timer = setTimeout(() => this.finish(job, { error: "timeout" }), time);
  }

  pump() {
    for (const job of [...this.waiting.values()].sort((a, b) => a.urgency - b.urgency)) {
      if (!this.voice || (job.urgency >= PREPARING && this.sent.size >= AT_ONCE)) return;
      this.waiting.delete(job.key);
      this.sent.set(job.key, job);
      this.send(job);
    }
  }

  async send(job) {
    try {
      if (job.urgency >= PREPARING) { // listeners' pieces were looked up already
        this.limit(job, WAIT_PREPARING);
        if (await this.env.SPEECH.head(job.key) && !job.asked.length) return this.finish(job, {});
        if (this.sent.get(job.key) !== job) return;
      }
      this.voice.send(JSON.stringify({ key: job.key, text: job.text, quiet: job.quiet, urgency: job.urgency }));
    } catch (error) {
      console.error(error);
      this.finish(job, { error: "away" });
    }
  }

  finish(job, result) {
    clearTimeout(job.timer);
    for (const list of [this.sent, this.waiting]) if (list.get(job.key) === job) list.delete(job.key);
    for (const answer of job.asked.splice(0)) answer(result);
    this.pump();
  }

  async webSocketMessage(socket, message) {
    if (typeof message === "string") {
      const { key, error } = JSON.parse(message);
      const job = this.sent.get(key);
      return job && this.finish(job, { error });
    }
    const head = new DataView(message).getUint32(0), { key, starts } = JSON.parse(new TextDecoder().decode(new Uint8Array(message, 4, head)));
    const audio = message.slice(4 + head);
    const kept = keep(this.env, key, audio, starts); // the listener does not wait for this
    const job = this.sent.get(key);
    if (job) this.finish(job, { audio, starts });
    await kept;
  }

  /** The computer is gone: listeners get the voice in their own browser instead. */
  release() {
    const jobs = [...this.sent.values(), ...this.waiting.values()];
    this.sent.clear();
    this.waiting.clear();
    for (const job of jobs) this.finish(job, { error: "away" });
  }
  webSocketClose() { if (!this.voice) this.release(); }
  webSocketError() { this.webSocketClose(); }
}
