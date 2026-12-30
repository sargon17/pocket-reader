// Plays an article: asks for the next pieces of speech, plays them one after the other, and says which word is heard.
// The speech comes from the first of these that has it: the pieces the site keeps, this browser's own voice (voice-worker.js), and
// our own computer. Where the site keeps nothing from browsers, our computer goes first and this browser is the last resort.
import { chunks } from "./words.js";

const RATE = 24000, AHEAD = 4, BACKGROUND = 100, AT_ONCE = 10; // AHEAD: pieces ready or on their way after the one that plays. AT_ONCE: some are made while others upload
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

const rest = time => new Promise(done => setTimeout(done, time));
const post = (path, body, time = 20_000) => fetch("/read/api/" + path, { method: "POST", body, signal: AbortSignal.timeout(time),
  headers: typeof body === "string" ? { "Content-Type": "application/json" } : {} });

export class Player extends EventTarget {
  /** `blocks`: [{ kind, text, words: [{ start, end, index }] }]; `words`: all of them in order, with their `block`. */
  constructor(blocks, words) {
    super();
    Object.assign(this, { blocks, words, word: 0, job: 0, rate: 1, wanted: false, state: "ready", pieces: [], at: 0, running: false });
    this.all = [...serverPieces(blocks)].map(piece => ({ ...piece, id: piece.quiet + piece.text }));
    Object.assign(this, { ways: ["box", "any"], saves: false, kept: new Set(), requests: new Map(), asked: new Map(), voice: "off" });
    this.opened = this.open().catch(() => {});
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

  /** Asks what is kept, and whether this browser can make the rest. */
  async open() {
    for (let i = 0; i < this.all.length; i += 400) {
      const some = this.all.slice(i, i + 400), response = await post("saved", JSON.stringify(some.map(({ text, quiet }) => ({ text, quiet }))));
      if (!response.ok) return;
      const { saves, kept } = await response.json();
      this.saves = saves;
      if (!saves) return;
      some.forEach((piece, n) => { if (kept[n] === "1") this.kept.add(piece.id); });
    }
    if (this.kept.size === this.all.length) return;
    const phone = /Mobi|Android/.test(navigator.userAgent) || (/Mac/.test(navigator.userAgent) && navigator.maxTouchPoints > 1);
    const { able, why } = await new Promise(done => {
      this.hire();
      this.probed = done;
      this.worker.onerror = event => done({ able: null, why: event.message });
      setTimeout(done, 15_000, { able: null, why: "no answer" });
      this.worker.postMessage({ probe: { phone } });
    });
    if (why) this.report("probe", why);
    this.ways = able ? [able, "box", "any"] : ["box", "any"];
  }
  /** The site's log. Never the text. */
  report(where, why) { if (this.saves) post("trouble", `${where}: ${why}`).catch(() => {}); }

  /** The sound of a piece and the start of each word, from the first way that has it. Lower urgency goes first. */
  want(piece, urgency) {
    let request = this.requests.get(piece.id);
    if (!request) {
      request = { urgency };
      request.sound = this.get(piece, request);
      this.requests.set(piece.id, request);
      request.sound.catch(() => this.requests.delete(piece.id));
    } else if (urgency < request.urgency) {
      request.urgency = urgency;
      this.worker?.postMessage({ urge: { id: piece.id, urgency } });
    }
    return request.sound;
  }
  async get(piece, request) {
    await this.opened;
    if (this.kept.has(piece.id)) try { return await this.ask(piece, request, true); } catch { this.kept.delete(piece.id); }
    for (let error; ;) {
      const way = this.ways[0];
      if (!way) throw error ?? new Error("voice");
      try { return await (way === "box" ? this.ask(piece, request) : this.make(piece, request, way)); } catch (reason) {
        error = reason;
        if (this.ways[0] !== way) continue; // another piece found out first
        this.ways.shift();
        this.report(way, reason.message);
        this.change();
      }
    }
  }

  /** From the site, twice if it must. */
  async ask(piece, request, saved) {
    for (let tries = 0; ; tries++) {
      try {
        const response = await post("speech", JSON.stringify({ text: piece.text, quiet: piece.quiet, urgency: Math.min(9, request.urgency), saved }), 12_000);
        if (response.status === 429 && tries < 6) { await rest(5000); continue; }
        if (!response.ok) throw new Error("speech " + response.status);
        if (this.saves) this.kept.add(piece.id);
        return { sound: await response.blob(), starts: response.headers.get("X-Starts").split(",").map(Number) };
      } catch (error) {
        if (tries || saved) throw error;
        await rest(1000);
      }
    }
  }

  /** From this browser's own voice. Where the site keeps pieces, `stored` tells when it has this one. */
  async make(piece, request, way) {
    await this.load(way);
    const { samples, starts } = await new Promise((done, fail) => {
      this.asked.set(piece.id, { done, fail });
      this.worker.postMessage({ speak: { id: piece.id, text: piece.text, urgency: request.urgency } });
    });
    const sound = wav(samples, piece.quiet);
    return { sound, starts, stored: this.saves ? this.save(piece, sound, starts) : null };
  }
  async save(piece, sound, starts) {
    const form = new FormData();
    form.set("piece", JSON.stringify({ text: piece.text, quiet: piece.quiet }));
    form.set("starts", starts.map(at => at.toFixed(2)).join(","));
    form.set("audio", sound);
    for (let tries = 0; tries < 4; tries++) {
      if (tries) await rest(5000);
      const response = await post("save", form, 60_000).catch(() => null);
      if (response?.ok) {
        this.kept.add(piece.id);
        return true;
      }
      if (response && response.status !== 429 && response.status < 500) break;
    }
    return false;
  }

  /** Makes the rest of the article while the page is open, from here to the end and then what came before, so the site has all of it. */
  async finish() {
    if (this.finishing) return;
    this.finishing = true;
    await this.opened;
    if (!this.saves) return; // our computer does it: prepareSpeech in read.js
    const from = Math.max(0, this.all.findIndex(piece => piece.words.at(-1).index >= this.word));
    const list = [...this.all.slice(from), ...this.all.slice(0, from)].entries();
    const work = async () => {
      for (const [i, piece] of list) {
        if (this.kept.has(piece.id)) continue;
        const { stored } = await this.want(piece, BACKGROUND + i);
        await stored;
        if (this.kept.has(piece.id)) this.requests.delete(piece.id); // lets go of the sound
      }
    };
    await Promise.all(Array.from({ length: AT_ONCE }, work)).catch(() => {});
    this.finishing = false;
  }

  /** Gets the first pieces before Play, so the sound starts at once. The voice for this browser is large: it waits for Play. */
  async warm() {
    await this.opened;
    for (const [i, piece] of [...this.plan(this.word)].slice(0, 2).entries()) {
      if (this.kept.has(piece.id) || this.ways[0] === "box") this.want(piece, i + 1).catch(() => {});
    }
  }

  hire() {
    this.worker ??= new Worker(new URL("voice-worker.js", import.meta.url), { type: "module" });
    this.worker.onmessage = ({ data }) => {
      if (data.able !== undefined) this.probed(data);
      if (data.progress) { this.share = data.progress / data.total; this.size = data.total; this.change(); }
      if (data.spoken) { this.asked.get(data.spoken.id)?.done(data.spoken); this.asked.delete(data.spoken.id); }
    };
  }
  /** Loads the voice into this browser, once for each way. */
  load(way) {
    if (this.loaded?.way === way) return this.loaded.ready;
    Object.assign(this, { voice: "loading", share: 0 });
    this.hire();
    const ready = new Promise((done, fail) => {
      const failed = (reason, why) => {
        this.worker?.terminate();
        Object.assign(this, { worker: null, voice: "off", reason, loaded: null });
        const error = new Error(why ?? reason);
        fail(error);
        for (const job of this.asked.values()) job.fail(error);
        this.asked.clear();
      };
      const usual = this.worker.onmessage;
      this.worker.onmessage = message => {
        usual(message);
        if (message.data.ready) { this.voice = "ready"; this.change(); done(); }
        if (message.data.failed) failed(message.data.failed, message.data.why);
      };
      this.worker.onerror = event => failed("voice", event.message);
      this.worker.postMessage({ load: way });
    });
    this.loaded = { way, ready };
    this.change();
    return ready;
  }

  fail() {
    this.audio.pause();
    Object.assign(this, { state: "failed", wanted: false, pieces: [], running: false });
    this.change();
  }

  /** The pieces from `word` to the end, each with its words. */
  *plan(word) {
    for (const piece of this.all) if (piece.words.at(-1).index >= word) yield { ...piece, skip: Math.max(0, word - piece.words[0].index) };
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
      this.want(piece, index - this.at).then(spoken => { if (job === this.job) this.heard({ index, ...spoken }); }, () => { if (job === this.job) this.fail(); });
    }
  }

  heard({ index, sound, starts }) {
    const piece = this.pieces[index];
    Object.assign(piece, { starts, url: URL.createObjectURL(sound), seconds: starts.at(-1) });
    if (!this.running) this.playPiece();
  }

  playPiece() {
    const piece = this.pieces[this.at];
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

  /** Only what is ready without a gap counts: pieces come in any order. */
  enough() {
    if (this.ways[0] === "box" || this.kept.has(this.pieces[this.at].id)) return true; // much faster than listening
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

  /** True while the listener waits for this browser to get its voice. */
  get loading() { return this.wanted && !this.running && this.voice === "loading"; }
  /** True while the listener waits for speech that is not ready. */
  get waiting() { return this.wanted && !this.running && !this.loading; }

  play() {
    this.wanted = true;
    if (!this.running) {
      // The speech may come later than the click allows, and browsers allow sound only from a click: start the element now, silent.
      this.audio.src = URL.createObjectURL(wav(new Float32Array(240), 0));
      this.audio.play().catch(() => {});
    }
    if (this.state === "failed") Object.assign(this, { state: "ready", ways: ["box", "any"] });
    this.finish();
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
    if (this.wanted) return this.start(word);
    this.release();
    this.job++;
    Object.assign(this, { pieces: [], at: 0, running: false });
    this.show(word);
    this.change();
  }
}
