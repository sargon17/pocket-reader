// Plays an article: asks for the next pieces of speech, plays them one after the other, and says which word is heard.
// The speech comes from our server, ready or made in about a second. When the server has no voice, the voice worker makes it here.
import { chunks } from "./words.js";

const RATE = 24000, AHEAD = 4; // pieces ready or on their way after the one that plays
const HEAD_START = 3; // seconds to listen to before the sound starts, or starts again after it ran dry
const PAUSE = { heading: 0.45, paragraph: 0.3 };

/** 16-bit WAV with `quiet` seconds of silence at the end. An <audio> element keeps the pitch at 2×; Web Audio does not. */
function wav(samples, quiet) {
  const length = samples.length + Math.round(quiet * RATE), view = new DataView(new ArrayBuffer(44 + length * 2));
  const text = (at, s) => [...s].forEach((c, i) => view.setUint8(at + i, c.charCodeAt(0)));
  text(0, "RIFF"); view.setUint32(4, 36 + length * 2, true); text(8, "WAVEfmt ");
  view.setUint32(16, 16, true); view.setUint16(20, 1, true); view.setUint16(22, 1, true);
  view.setUint32(24, RATE, true); view.setUint32(28, RATE * 2, true); view.setUint16(32, 2, true); view.setUint16(34, 16, true);
  text(36, "data"); view.setUint32(40, length * 2, true);
  new Int16Array(view.buffer, 44).set(Int16Array.from(samples, v => Math.max(-1, Math.min(1, v)) * 32767));
  return new Blob([view], { type: "audio/wav" });
}

/** The article in the pieces the server speaks. They do not depend on where listening starts, so everyone asks for the same ones. */
export function* serverPieces(blocks) {
  for (const [b, block] of blocks.entries()) {
    const list = chunks(block.text, 0, 180, b === 0 ? 100 : 180);
    for (const [i, { start, end }] of list.entries()) {
      const words = block.words.filter(w => w.start >= start && w.start < end);
      if (words.length) yield { text: block.text.slice(start, words.at(-1).end), words, quiet: i < list.length - 1 ? 0 : PAUSE[block.kind] ?? PAUSE.paragraph };
    }
  }
}

export class Player extends EventTarget {
  /** `blocks`: [{ kind, text, words: [{ start, end, index }] }]; `words`: all of them in order, with their `block`. */
  constructor(blocks, words) {
    super();
    Object.assign(this, { blocks, words, word: 0, job: 0, rate: 1, wanted: false, state: "off", pieces: [], at: 0, running: false });
    Object.assign(this, { server: true, state: "ready", spoken: new Map() }); // text: promise of its sound
    this.audio = new Audio();
    this.audio.addEventListener("ended", () => this.next());
    this.audio.addEventListener("pause", () => { // from outside: a headset, another app
      if (this.wanted && !this.audio.ended && !this.switching) this.pause();
    });
    this.audio.addEventListener("playing", () => { this.switching = false; this.follow(); });
  }

  change() { this.dispatchEvent(new Event("change")); }
  show(word) {
    if (word === this.word) return;
    this.word = word;
    this.dispatchEvent(new Event("word"));
  }

  /** Asks the server for a piece, twice if it must. A piece that is here is not asked for again. */
  ask(piece, urgency) {
    const id = piece.quiet + piece.text;
    if (!this.spoken.has(id)) {
      const once = async () => {
        const response = await fetch("/read/api/speech", { method: "POST", signal: AbortSignal.timeout(12_000),
          headers: { "Content-Type": "application/json" }, body: JSON.stringify({ text: piece.text, quiet: piece.quiet, urgency }) });
        if (!response.ok) {
          this.saves ||= Boolean((await response.json().catch(() => null))?.save);
          throw new Error("speech " + response.status);
        }
        return { sound: await response.blob(), starts: response.headers.get("X-Starts").split(",").map(Number) };
      };
      const sound = once().catch(async error => {
        if (this.saves) throw error; // no computer will make it: this browser does
        await new Promise(done => setTimeout(done, 1000));
        return once();
      });
      this.spoken.set(id, sound);
      sound.catch(() => this.spoken.delete(id));
    }
    return this.spoken.get(id);
  }

  /** Gives the site a piece this browser made, so nobody has to make it again. */
  save(piece, audio, starts) {
    const form = new FormData();
    form.set("piece", JSON.stringify({ text: piece.text, quiet: piece.quiet }));
    form.set("starts", starts.map(at => at.toFixed(2)).join(","));
    form.set("audio", audio);
    fetch("/read/api/save", { method: "POST", body: form }).catch(() => {});
  }

  /** Gets the first pieces before Play, so the sound starts at once. */
  warm() {
    if (!this.server) return;
    for (const [i, piece] of [...this.plan(this.word)].slice(0, 2).entries()) this.ask(piece, i + 1).catch(() => this.leaveServer());
  }

  /** The server has no voice for us: from now on this browser makes it. */
  leaveServer() {
    if (!this.server) return;
    Object.assign(this, { server: false, state: "off" });
    this.spoken.clear();
    if (!this.wanted) return;
    this.release();
    this.job++;
    this.switching = true;
    this.audio.pause();
    Object.assign(this, { pieces: [], at: 0, running: false });
    this.load();
  }

  load() {
    this.state = "loading";
    this.share = 0;
    this.worker = new Worker(new URL("voice-worker.js", import.meta.url), { type: "module" });
    this.worker.onerror = () => this.fail("voice");
    this.worker.onmessage = ({ data }) => {
      if (data.progress) { this.share = data.progress / data.total; this.size = data.total; this.change(); }
      if (data.failed) this.fail(data.failed);
      if (data.ready) { this.state = "ready"; this.change(); if (this.wanted) this.start(this.word); }
      if (data.spoken?.job === this.job) this.heard(data.spoken);
    };
    this.worker.postMessage({ load: true });
    this.change();
  }

  fail(reason) {
    this.worker?.terminate();
    this.audio.pause();
    Object.assign(this, { worker: null, state: "failed", reason, wanted: false, pieces: [], running: false });
    this.change();
  }

  /** The pieces from `word` to the end, each with its words. */
  *plan(word) {
    if (this.server || this.saves) {
      for (const piece of serverPieces(this.blocks)) if (piece.words.at(-1).index >= word) yield { ...piece, skip: Math.max(0, word - piece.words[0].index) };
      return;
    }
    const from = this.words[word];
    for (let b = from.block; b < this.blocks.length; b++) {
      const block = this.blocks[b];
      if (!block.words) continue;
      const list = chunks(block.text, b === from.block ? from.start : 0, 180, b === from.block ? 100 : 180);
      for (const [i, { start, end }] of list.entries()) {
        const words = block.words.filter(w => w.start >= start && w.start < end);
        if (!words.length) continue;
        const quiet = i < list.length - 1 ? 0 : PAUSE[block.kind] ?? PAUSE.paragraph;
        yield { text: block.text.slice(start, words.at(-1).end), words, quiet };
      }
    }
  }

  start(word) {
    this.release();
    this.job++;
    this.switching = true;
    this.audio.pause();
    this.coming = this.plan(word);
    this.pieces = [];
    this.at = 0;
    this.running = false;
    this.show(word);
    this.fill();
    this.change();
  }

  release() { for (const piece of this.pieces) if (piece.url) URL.revokeObjectURL(piece.url); }

  fill() {
    while (this.pieces.length <= this.at + AHEAD) {
      const { value: piece, done } = this.coming.next();
      if (done) break;
      this.pieces.push(piece);
      const job = this.job, index = this.pieces.length - 1;
      const make = () => { if (job === this.job) this.worker.postMessage({ speak: { job, index, text: piece.text } }); };
      if (!this.server) this.saves ? this.ask(piece, 5).then(spoken => { if (job === this.job) this.heard({ index, ...spoken }); }, make) : make();
      else this.ask(piece, index - this.at).then(spoken => { if (job === this.job) this.heard({ index, ...spoken }); }, () => {
        piece.failed = true;
        if (job === this.job && index === this.at) this.playPiece();
      });
    }
  }

  heard({ index, samples, sound, starts }) {
    const piece = this.pieces[index];
    piece.starts = starts;
    if (!sound) {
      sound = wav(samples, piece.quiet);
      if (this.saves) this.save(piece, sound, starts);
    }
    piece.url = URL.createObjectURL(sound);
    piece.seconds = samples ? samples.length / RATE : starts.at(-1);
    if (!this.running) this.playPiece();
  }

  playPiece() {
    const piece = this.pieces[this.at];
    if (piece?.failed) {
      this.show(piece.words[piece.skip].index);
      return this.leaveServer();
    }
    if (!piece?.url) this.running = false;
    if (!piece?.url || (!this.running && !this.enough())) return this.change(); // heard() comes back here
    this.running = true;
    this.switching = true;
    this.audio.src = piece.url;
    // Listening starts in the middle of this piece. Safari takes the time only when it knows the length.
    if (piece.skip) this.audio.addEventListener("loadedmetadata", () => { if (this.pieces[this.at] === piece) this.audio.currentTime = piece.starts[piece.skip]; }, { once: true });
    this.audio.defaultPlaybackRate = this.audio.playbackRate = this.rate;
    if (this.wanted) this.audio.play().catch(error => { if (error.name === "NotAllowedError") this.pause(); });
    this.change();
  }

  /** Only what is ready without a gap counts: saved pieces can come before the ones this browser makes. */
  enough() {
    if (this.server) return true; // much faster than listening
    const left = this.pieces.slice(this.at), gap = left.findIndex(piece => !piece.url), ready = gap < 0 ? left : left.slice(0, gap);
    return ready.length > 0 && (ready.length === left.length || ready.reduce((sum, piece) => sum + piece.seconds, 0) >= HEAD_START * this.rate);
  }

  next() {
    const done = this.pieces[this.at];
    if (!done || !this.running) return;
    URL.revokeObjectURL(done.url);
    done.url = null;
    this.at++;
    this.fill();
    if (this.at < this.pieces.length) return this.playPiece();
    Object.assign(this, { wanted: false, pieces: [], at: 0, running: false });
    this.show(0);
    this.change();
  }

  /** Follows the word while the sound plays. */
  follow() {
    cancelAnimationFrame(this.frame);
    const tick = () => {
      const piece = this.pieces[this.at];
      if (!piece?.starts || !this.running || this.audio.paused) return;
      const heard = piece.starts.findLastIndex(start => start <= this.audio.currentTime + 0.02);
      this.show(piece.words[Math.max(0, heard)].index);
      this.frame = requestAnimationFrame(tick);
    };
    tick();
    this.change();
  }

  /** True while the listener waits for speech that is not ready. */
  get waiting() { return this.wanted && this.state === "ready" && !this.running; }

  play() {
    this.wanted = true;
    if (!this.running) {
      // The speech may come later than the click allows, and browsers allow sound only from a click: start the element now, silent.
      this.audio.src = URL.createObjectURL(wav(new Float32Array(240), 0));
      this.audio.play().catch(() => {});
    }
    if (this.state === "off" || this.state === "failed") return this.load();
    if (this.state === "loading") return this.change();
    if (this.running) {
      this.switching = true;
      this.audio.play().catch(() => this.pause());
    } else if (!this.pieces.length) this.start(this.word);
    this.change();
  }

  pause() {
    this.wanted = false;
    this.audio.pause();
    this.change();
  }

  toggle() { this.wanted ? this.pause() : this.play(); }

  setRate(rate) {
    this.rate = this.audio.defaultPlaybackRate = this.audio.playbackRate = rate;
    this.change();
  }

  /** Moves to a word; keeps playing or stays paused. */
  go(word) {
    if (this.state === "ready" && this.wanted) return this.start(word);
    if (this.state === "ready") {
      this.worker?.postMessage({ stop: true });
      this.release();
      this.job++;
      Object.assign(this, { pieces: [], at: 0, running: false });
    }
    this.show(word);
    this.change();
  }
}
