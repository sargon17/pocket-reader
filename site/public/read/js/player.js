// Plays an article: asks the voice worker for the next pieces, plays them one after the other, and says which word is heard.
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
  return URL.createObjectURL(new Blob([view], { type: "audio/wav" }));
}

export class Player extends EventTarget {
  /** `blocks`: [{ kind, text, words: [{ start, end, index }] }]; `words`: all of them in order, with their `block`. */
  constructor(blocks, words) {
    super();
    Object.assign(this, { blocks, words, word: 0, job: 0, rate: 1, wanted: false, state: "off", pieces: [], at: 0, running: false });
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

  load() {
    this.state = "loading";
    this.share = 0;
    this.worker = new Worker(new URL("voice-worker.js", import.meta.url), { type: "module" });
    this.worker.onerror = () => this.fail("voice");
    this.worker.onmessage = ({ data }) => {
      if (data.progress) { this.share = data.progress / data.total; this.change(); }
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
      this.worker.postMessage({ speak: { job: this.job, index: this.pieces.length - 1, text: piece.text } });
    }
  }

  heard({ index, samples, starts }) {
    const piece = this.pieces[index];
    piece.starts = starts;
    piece.url = wav(samples, piece.quiet);
    piece.seconds = samples.length / RATE;
    if (!this.running) this.playPiece();
  }

  playPiece() {
    const piece = this.pieces[this.at];
    if (!piece?.url) this.running = false;
    if (!this.running && !this.enough()) return this.change(); // heard() comes back here
    this.running = true;
    this.switching = true;
    this.audio.src = piece.url;
    this.audio.defaultPlaybackRate = this.audio.playbackRate = this.rate;
    if (this.wanted) this.audio.play().catch(error => { if (error.name === "NotAllowedError") this.pause(); });
    this.change();
  }

  /** Pieces come in order, so everything ready is one stretch from the piece to play. */
  enough() {
    const left = this.pieces.slice(this.at), ready = left.filter(piece => piece.url);
    return ready.length > 0 && (ready.length === left.length || ready.reduce((sum, piece) => sum + piece.seconds, 0) >= HEAD_START * this.rate);
  }

  next() {
    const done = this.pieces[this.at];
    if (!done) return;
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
      if (!piece?.starts || this.audio.paused) return;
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
    if (this.state === "off" || this.state === "failed") {
      // The download outlasts the click, and browsers allow sound only from a click: start the element now, silent.
      this.audio.src = wav(new Float32Array(240), 0);
      this.audio.play().catch(() => {});
      return this.load();
    }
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
      this.worker.postMessage({ stop: true });
      this.release();
      this.job++;
      Object.assign(this, { pieces: [], at: 0, running: false });
    }
    this.show(word);
    this.change();
  }
}
