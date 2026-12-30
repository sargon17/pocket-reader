// Pocket TTS on onnxruntime-web: the generation loop of third_party/PocketTTS.cpp, one text at a time.
// The models come from tools/web_model.py.
export const SAMPLE_RATE = 24000;
const LAYERS = 6, HEADS = 16, HEAD_SIZE = 64, ROW = HEADS * HEAD_SIZE, POSITIONS = 1000;
const TEMPERATURE = 0.3, EOS_THRESHOLD = -4, MIN_FRAMES = 6, FRAMES_PER_DECODE = 15, FADE_IN = 120;

function halfToFloat(half) {
  const sign = half & 0x8000 ? -1 : 1, exponent = (half >> 10) & 31, fraction = half & 1023;
  if (exponent === 0) return sign * fraction * 2 ** -24;
  if (exponent === 31) return fraction ? NaN : sign * Infinity;
  return sign * (1 + fraction / 1024) * 2 ** (exponent - 15);
}

/** The voice file (`.kv`): the model's cache after it has heard the speaker. */
export function readVoice(buffer) {
  const view = new DataView(buffer);
  if (view.getUint32(0, true) !== 0x3143564b || view.getInt32(16, true) !== LAYERS * 3) throw new Error("Bad voice file");
  const past = [];
  let at = 20, step = 0;
  for (let i = 0; i < LAYERS * 3; i++) {
    const dims = view.getInt32(at, true);
    const type = view.getInt32(at + 4 + 8 * dims, true);
    const bytes = Number(view.getBigInt64(at + 8 + 8 * dims, true));
    at += 16 + 8 * dims;
    if (type === 7) step = Number(view.getBigInt64(at, true));
    else {
      const half = new Uint16Array(buffer.slice(at, at + bytes));
      past.push(Float32Array.from(half, halfToFloat));
    }
    at += bytes;
  }
  return { step, past };
}

/** Text as the model expects it (`prepare_text`). */
export function prepare(raw) {
  let text = raw.replace(/[‘’]/g, "'").replace(/\s+/g, " ").trim().replace(/([.!?…]) ?[,;:]/g, "$1");
  const tail = text.split(" ").length <= 4 ? 5 : 3; // frames after the end mark
  text = text.charAt(0).toUpperCase() + text.slice(1);
  const [, core, closers] = /^(.*?)(["'”)\]» ]*)$/s.exec(text);
  if (core && !/[.!?…]$/.test(core)) {
    const strong = core.replace(/[,;:\-–— ]+$/, "");
    text = strong === core ? text + "." : strong + "." + closers.trimStart();
  }
  return { text, tail };
}

function gaussian() {
  return Math.sqrt(-2 * Math.log(1 - Math.random())) * Math.cos(2 * Math.PI * Math.random());
}

export class Engine {
  /** `models`: { main, flow, text, decoder } as bytes; `voice` from readVoice. */
  static async load(ort, models, voice, encode) {
    const engine = new this();
    Object.assign(engine, { ort, voice, encode, times: { main: 0, flow: 0, decode: 0 } });
    for (const name of ["main", "flow", "text", "decoder"]) {
      engine[name] = await ort.InferenceSession.create(models[name], { executionProviders: ["wasm"], graphOptimizationLevel: "all" });
      models[name] = null; // ONNX Runtime has its own copy now
    }
    engine.cache = Array.from({ length: LAYERS * 2 }, (_, i) => {
      const cache = new Float32Array(POSITIONS * ROW);
      cache.set(voice.past[i]);
      return cache;
    });
    voice.past = null; // it stays at the start of the cache: generation only writes after it
    return engine;
  }

  float(data, dims) { return new this.ort.Tensor("float32", data, dims); }

  async runMain(sequence, text) {
    const feeds = { sequence, text_embeddings: text, step: new this.ort.Tensor("int64", BigInt64Array.of(BigInt(this.step)), [1]) };
    this.cache.forEach((cache, i) => {
      feeds["past_" + i] = this.float(cache.subarray(0, this.step * ROW), [1, this.step, HEADS, HEAD_SIZE]);
    });
    const out = await this.main.run(feeds);
    this.cache.forEach((cache, i) => cache.set(out["new_" + i].data, this.step * ROW));
    this.step += sequence.dims[1] + text.dims[1];
    return out;
  }

  /** The first state of the decoder is all zeros, as StateBufferIO::reset. */
  freshDecoder() {
    const state = {};
    for (const meta of this.decoder.inputMetadata) {
      if (meta.name === "latent") continue;
      const size = meta.shape.reduce((a, b) => a * b, 1);
      const data = meta.type === "bool" ? new Uint8Array(size) : meta.type === "int64" ? new BigInt64Array(size)
        : meta.type === "float16" ? new Uint16Array(size) : new Float32Array(size);
      state[meta.name] = new this.ort.Tensor(meta.type, data, meta.shape);
    }
    return state;
  }

  async decode(latents, state) {
    const latent = this.float(Float32Array.from(latents.flatMap(l => [...l])), [1, latents.length, 32]);
    const out = await this.decoder.run({ latent, ...state });
    for (const name in state) state[name] = out["out_" + name];
    return out.audio_frame.data;
  }

  /** Speaks one chunk. `alive` is asked between frames; false stops and returns null. */
  async speak(raw, alive = async () => true) {
    const { text, tail } = prepare(raw);
    const ids = this.encode(text);
    this.step = this.voice.step;
    const tokens = new this.ort.Tensor("int64", BigInt64Array.from(ids, BigInt), [1, ids.length]);
    const { embeddings } = await this.text.run({ token_ids: tokens });
    await this.runMain(this.float(new Float32Array(0), [1, 0, 32]), embeddings);

    const limit = Math.min(Math.ceil((ids.length / 3 + 2) * 12.5), POSITIONS - this.step);
    const noText = this.float(new Float32Array(0), [1, 0, 1024]);
    const zero = this.float(Float32Array.of(0), [1, 1]), one = this.float(Float32Array.of(1), [1, 1]);
    const state = this.freshDecoder(), audio = [];
    let latent = new Float32Array(32).fill(NaN), waiting = [], end = Infinity;
    // Where decode() has a thread of its own (speaker/voice.mjs), sound is made while the next frames are generated.
    // Elsewhere the two take turns: ONNX Runtime in a browser cannot run two models at once.
    let decoding = Promise.resolve();
    const decode = latents => {
      decoding = decoding.then(async () => {
        const t = performance.now();
        audio.push(await this.decode(latents, state));
        this.times.decode += performance.now() - t;
      });
      decoding.catch(() => {}); // awaited at the end
    };
    for (let frame = 0; frame < limit; frame++) {
      if (!await alive()) { await decoding; return null; }
      let t = performance.now();
      const { conditioning, eos_logit } = await this.runMain(this.float(latent, [1, 1, 32]), noText);
      this.times.main += performance.now() - t;
      if (frame >= MIN_FRAMES && end === Infinity && eos_logit.data[0] > EOS_THRESHOLD) end = frame + tail;
      if (frame >= end) break;
      t = performance.now();
      const noise = Float32Array.from({ length: 32 }, () => gaussian() * Math.sqrt(TEMPERATURE));
      const { flow_dir } = await this.flow.run({ c: conditioning, s: zero, t: one, x: this.float(noise, [1, 32]) });
      latent = noise.map((x, i) => x + flow_dir.data[i]);
      this.times.flow += performance.now() - t;
      waiting.push(latent);
      if (waiting.length === FRAMES_PER_DECODE) {
        decode(waiting);
        if (!this.decodesApart) await decoding;
        waiting = [];
      }
    }
    if (waiting.length) decode(waiting);
    await decoding;

    const samples = new Float32Array(audio.reduce((n, a) => n + a.length, 0));
    let at = 0;
    for (const piece of audio) { samples.set(piece, at); at += piece.length; }
    for (let i = 0; i < Math.min(FADE_IN, samples.length); i++) samples[i] *= i / (FADE_IN - 1);
    return samples;
  }
}
