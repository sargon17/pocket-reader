// Turns frames into sound in a thread of its own, while voice.mjs generates the next frames.
import { parentPort, workerData } from "node:worker_threads";
import * as native from "onnxruntime-node";

const { Engine } = await import(workerData.engine);
const engine = Object.assign(new Engine(), { ort: native, decoder: await native.InferenceSession.create(workerData.model, workerData.session) });
let state;
parentPort.on("message", async ({ fresh, latents }) => {
  if (fresh) state = engine.freshDecoder();
  try { parentPort.postMessage({ samples: Float32Array.from(await engine.decode(latents, state)) }); } catch (error) { parentPort.postMessage({ error }); }
});
