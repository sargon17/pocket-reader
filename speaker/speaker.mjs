// The computer with the voice. Connects to the site, and speaks the pieces the site sends (site/src/speaker.js has the protocol).
//   SPEAKER_KEY=… node speaker.mjs            optional: SITE, READER, THREADS
import { Worker } from "node:worker_threads";

const SITE = process.env.SITE ?? "wss://pocket-reader.tymofyeyev.com/read/api/speaker", VOICES = 2;
const log = (...words) => console.log(...words);

const waiting = [], idle = [], begun = new Map();
let socket, wait = 1000;

function next() {
  while (idle.length && waiting.length) {
    const job = waiting.shift();
    begun.set(job.key, performance.now());
    idle.shift().postMessage(job);
  }
}

function answer({ key, audio, starts, seconds, error }) {
  const took = (performance.now() - begun.get(key)) / 1000;
  begun.delete(key);
  log(error ? `failed: ${error}` : `${seconds.toFixed(1)} s of speech in ${took.toFixed(2)} s`); // never the text
  if (socket?.readyState !== WebSocket.OPEN) return;
  if (error) return socket.send(JSON.stringify({ key, error }));
  const head = Buffer.from(JSON.stringify({ key, starts })), size = Buffer.alloc(4);
  size.writeUInt32BE(head.length);
  socket.send(Buffer.concat([size, head, audio]));
}

function connect() {
  const mine = socket = new WebSocket(SITE, { headers: { Authorization: "Bearer " + process.env.SPEAKER_KEY } });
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
    waiting.length = 0;
    log(`disconnected (${reason}), again in ${wait / 1000} s`);
    setTimeout(connect, wait);
    wait = Math.min(wait * 2, 30_000);
  };
  mine.onopen = () => { heard = Date.now(); wait = 1000; log("connected"); };
  mine.onmessage = ({ data }) => {
    heard = Date.now();
    if (data === "pong") return;
    waiting.push(JSON.parse(data));
    next();
  };
  mine.onclose = event => again(event.reason || event.code);
  mine.onerror = () => again("error");
}

if (!process.env.SPEAKER_KEY) throw new Error("SPEAKER_KEY is missing");
let ready = 0;
for (let i = 0; i < VOICES; i++) {
  const voice = new Worker(new URL("voice.mjs", import.meta.url));
  voice.on("message", message => {
    if (message.ready) { if (++ready === VOICES) connect(); } else answer(message);
    idle.push(voice);
    next();
  });
  voice.on("error", error => { console.error(error); process.exit(1); }); // systemd starts it again
}
