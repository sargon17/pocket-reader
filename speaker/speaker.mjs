// The computer with the voice. Connects to the site, and speaks the pieces the site sends (site/src/speaker.js has the protocol).
//   SPEAKER_KEY=… node speaker.mjs            optional: SITE, READER, ENGINE, WEIGHTS, THREADS
import { spawn } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const here = new URL(".", import.meta.url).pathname;
const { SITE = "wss://pocket-reader.tymofyeyev.com/read/api/speaker", SPEAKER_KEY, THREADS = "0",
  ENGINE = join(here, "engine/engine"), WEIGHTS = join(here, "voice.bin") } = process.env;
if (!SPEAKER_KEY) throw new Error("SPEAKER_KEY is missing");
const log = (...words) => console.log(...words); // never the text

// The page's own code, so both voices read the text the same way. READER is site/public/read, or a copy of it.
const reader = process.env.READER ?? join(here, "../site/public/read");
const [{ prepare, SAMPLE_RATE }, { makeTokenizer }, { silences, tokens, wordStarts }] =
  await Promise.all(["engine", "tokenizer", "words"].map(name => import(join(reader, "js", name + ".js"))));
const models = join(reader, "vendor/models"), manifest = JSON.parse(readFileSync(join(models, "manifest.json")));
const encode = makeTokenizer(JSON.parse(Buffer.concat(manifest.tokenizer.parts.map(part => readFileSync(join(models, part))))));

const jobs = new Map(); // key: { text, quiet, urgency, begun }
let socket, wait = 1000;

// The engine in C++ (engine/engine.cpp) makes many pieces at once, the most urgent first.
const engine = spawn(ENGINE, [WEIGHTS, THREADS], { stdio: ["pipe", "pipe", "inherit"] });
for (const event of ["error", "exit"]) engine.on(event, reason => { console.error("engine:", reason); process.exit(1); }); // systemd starts it again

function hear(message) {
  const { key, text, quiet, urgency = 0 } = JSON.parse(message);
  if (!jobs.has(key)) {
    if (!text) return;
    const { text: ready, tail } = prepare(text), ids = encode(ready);
    if (!ids.length) return answer(key, { error: "text" });
    jobs.set(key, { text, quiet, urgency, begun: performance.now() });
    engine.stdin.write(`${key} ${urgency} ${tail} ${ids}\n`);
  } else {
    jobs.get(key).urgency = urgency;
    engine.stdin.write(`${key} ${urgency}\n`);
  }
}

/** The engine's answers: a line with the key and the number of samples, then the samples. */
async function listen() {
  let chunks = [], have = 0, head = null, need = 0;
  for await (const chunk of engine.stdout) {
    chunks.push(chunk);
    have += chunk.length;
    while (head ? have >= need : chunks.some(part => part.includes(10))) {
      const all = Buffer.concat(chunks);
      if (!head) need = all.indexOf(10) + 1;
      const part = all.subarray(0, need), rest = all.subarray(need);
      chunks = [rest];
      have = rest.length;
      if (head) {
        spoken(head, new Float32Array(Uint8Array.from(part).buffer));
        head = null;
      } else {
        const [key, samples] = part.toString().trim().split(" ");
        head = key;
        need = samples * 4;
      }
    }
  }
}
listen();

async function spoken(key, speech) {
  const { text, quiet, urgency, begun } = jobs.get(key);
  try {
    if (!speech.length) throw new Error("the engine refused it");
    const seconds = speech.length / SAMPLE_RATE, starts = wordStarts(tokens(text).map(token => token.text), seconds, silences(speech));
    const samples = new Float32Array(speech.length + Math.round(quiet * SAMPLE_RATE));
    samples.set(speech);
    const audio = await compress(samples, urgency < 10);
    log(`${seconds.toFixed(1)} s of speech after ${((performance.now() - begun) / 1000).toFixed(2)} s`);
    answer(key, { starts: starts.map(at => at.toFixed(2)).join(",") }, audio);
  } catch (error) {
    console.error(error);
    answer(key, { error: "voice" });
  }
  jobs.delete(key);
}

const folder = mkdtempSync(join(tmpdir(), "pocket-reader-speaker-"));
process.on("exit", () => rmSync(folder, { recursive: true, force: true }));
for (const signal of ["SIGINT", "SIGTERM"]) process.on(signal, () => process.exit());
let files = 0;

/** AAC in an MP4 file, which every browser plays. FFmpeg can finish that format only in a real file. */
async function compress(samples, urgent) {
  const file = join(folder, `${files++}.m4a`);
  const ffmpeg = spawn("nice", ["-n", urgent ? 0 : 19, "ffmpeg", "-v", "error", "-y", "-f", "f32le", "-ar", SAMPLE_RATE, "-ac", "1", "-i", "pipe:0", "-c:a", "aac", "-b:a", "48k", "-movflags", "+faststart", file],
    { stdio: ["pipe", "ignore", "inherit"] });
  ffmpeg.stdin.on("error", () => {}); // its exit code says it
  ffmpeg.stdin.end(Buffer.from(samples.buffer));
  const code = await new Promise((done, fail) => ffmpeg.on("close", done).on("error", fail));
  if (code) throw new Error("ffmpeg " + code);
  const audio = readFileSync(file);
  rmSync(file);
  return audio;
}

function answer(key, about, audio) {
  if (socket?.readyState !== WebSocket.OPEN) return;
  if (!audio) return socket.send(JSON.stringify({ key, ...about }));
  const head = Buffer.from(JSON.stringify({ key, ...about })), size = Buffer.alloc(4);
  size.writeUInt32BE(head.length);
  socket.send(Buffer.concat([size, head, audio]));
}

function connect() {
  const mine = socket = new WebSocket(SITE, { headers: { Authorization: "Bearer " + SPEAKER_KEY } });
  mine.binaryType = "arraybuffer";
  let heard = Date.now(), over = false;
  // A dead connection can look open for minutes, so the site answers a ping.
  const pulse = setInterval(() => {
    if (Date.now() - heard > 50_000) return again("silent");
    if (mine.readyState === WebSocket.OPEN) mine.send("ping");
  }, 20_000);
  const again = reason => {
    if (over) return;
    over = true;
    clearInterval(pulse);
    try { mine.close(); } catch { /* it never opened */ }
    log(`disconnected (${reason}), again in ${wait / 1000} s`);
    setTimeout(connect, wait);
    wait = Math.min(wait * 2, 30_000);
  };
  mine.onopen = () => { heard = Date.now(); wait = 1000; log("connected"); };
  mine.onmessage = ({ data }) => {
    heard = Date.now();
    if (data !== "pong") hear(data);
  };
  mine.onclose = event => again(event.reason || event.code);
  mine.onerror = () => again("error");
}
connect();
