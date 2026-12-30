// Pocket TTS on the graphics chip, with WebGPU: the same model as engine.js, several texts at once, and nothing goes
// back to the processor between frames. The weights come from tools/web_graphics.py, in the order the shaders read them.
// Follows speaker/engine (engine.cpp and its .comp files).
import { prepare } from "./engine.js";

const LAYERS = 6, WIDTH = 1024, HEADS = 16, VOICE = 145, FLOW = 512, LATENT = 32;
const ROWS = 4;        // texts at once: they share each read of the weights, which takes most of the time
const OWN = 512;       // tokens and frames of a text
const TOKENS = 64;     // tokens that go in together
const FRAMES = 4;      // frames for each trip to the chip: longer trips would hold up the drawing of the page
const TRIPS = 2;       // on their way at once, so the chip never waits for us
const TEMPERATURE = 0.3, EOS_THRESHOLD = -4, MIN_FRAMES = 6;
// The decoder: 16 steps for a frame, 120 samples for a step. A tile is a stretch of sound, with some rows ahead of it.
const MIMI = 512, ROOM = 4096, STEPS = 128, BEFORE = 8, TILES = 4, WARM = 3, STEP = 120, MOST = ROOM / 16;

// ---------------------------------------------------------------- shaders of the language model

/** out = act(in · weights · scale + bias), for four rows. Each group shares the inputs of its 8-column panels out among `parts`. */
const product = ({ inputs, outputs, half = false, act = "", extra = "" }) => {
  const parts = Math.max(1, Math.min(16, inputs / 256)), across = 64 / parts, each = inputs / 4 / parts;
  const four = [0, 1, 2, 3], panels = Math.ceil(outputs / 8);
  return {
    at: rows => [Math.ceil(panels / across), Math.ceil(rows / 4)],
    code: `${half ? "enable f16;" : ""}
@group(0) @binding(0) var<storage, read> a: array<vec4f>;
@group(0) @binding(1) var<storage, read> w: array<${half ? "array<vec4<f16>, 2>" : "vec2u"}>;
@group(0) @binding(2) var<storage, read> facts: array<array<vec4f, 4>>;
@group(0) @binding(3) var<storage, read_write> o: array<vec4f>;
${extra}
var<workgroup> sums: array<array<vec4f, 8>, 64>;
@compute @workgroup_size(64) fn main(@builtin(local_invocation_index) me: u32, @builtin(workgroup_id) group: vec3u) {
  let part = me % ${parts}; let panel = group.x * ${across} + me / ${parts}; let row = group.y * 4;
  if (panel < ${panels}) {
    ${four.map(r => `var l${r} = vec4f(); var r${r} = vec4f(); let from${r} = (row + ${r}) * ${inputs / 4};`).join("\n    ")}
    var by = (panel * ${inputs / 4} + part * ${each}) * 4;
    for (var i = part * ${each}; i < (part + 1) * ${each}; i++) {
      ${four.map(r => `let x${r} = a[from${r} + i];`).join(" ")}
      ${four.map(c => `{ let q = w[by + ${c}]; let l = ${half ? "vec4f(q[0])" : "unpack4x8snorm(q.x)"}; let r = ${half ? "vec4f(q[1])" : "unpack4x8snorm(q.y)"};
        ${four.map(r => `l${r} = fma(vec4f(x${r}[${c}]), l, l${r}); r${r} = fma(vec4f(x${r}[${c}]), r, r${r});`).join("\n        ")} }`).join("\n      ")}
      by += 4;
    }
    sums[me] = array<vec4f, 8>(l0, r0, l1, r1, l2, r2, l3, r3);
  }
  workgroupBarrier();
  if (part != 0 || panel >= ${panels}) { return; }
  for (var i = 0u; i < 8; i++) {
    var v = vec4f();
    for (var p = 0u; p < ${parts}; p++) { v += sums[me + p][i]; }
    v = v * facts[panel][i % 2] + facts[panel][2 + i % 2];
    let item = row + i / 2; let column = panel * 2 + i % 2; let to = item * ${Math.ceil(outputs / 8) * 2} + column;
    ${act}
    o[to] = v;
  }
}` };
};
const GELU = "let u = clamp(v, vec4f(-10), vec4f(10)); v = v / (1 + exp(-1.5957691 * (u + 0.044715 * u * u * u)));";
const SILU = "v = v / (1 + exp(-clamp(v, vec4f(-80), vec4f(80))));";

/** Layer norm of a row for each group, then out = norm · scale + shift. `block`: of the flow, which moves the result by `moves`. */
const norm = ({ width, epsilon, block, plain }) => ({
  at: rows => [rows],
  code: `
@group(0) @binding(0) var<storage, read> a: array<vec4f>;
@group(0) @binding(1) var<storage, read_write> o: array<vec4f>;
${plain ? "" : "@group(0) @binding(2) var<storage, read> w: array<vec4f>;"}
${block === undefined ? "" : "@group(0) @binding(3) var<storage, read> moves: array<vec4f>;"}
const EACH = ${width / 256}u;
var<workgroup> sums: array<vec2f, 64>;
@compute @workgroup_size(64) fn main(@builtin(local_invocation_index) me: u32, @builtin(workgroup_id) group: vec3u) {
  let row = group.x * ${width / 4};
  var sum = vec2f();
  for (var i = me * EACH; i < (me + 1) * EACH; i++) { let x = a[row + i]; sum += vec2f(dot(x, vec4f(1)), dot(x, x)); }
  sums[me] = sum;
  workgroupBarrier();
  sum = vec2f();
  for (var i = 0u; i < 64; i++) { sum += sums[i]; }
  let mean = sum.x / ${width}; let by = inverseSqrt(sum.y / ${width} - mean * mean + ${epsilon});
  for (var i = me * EACH; i < (me + 1) * EACH; i++) {
    var v = (a[row + i] - mean) * by;
    ${plain ? "" : `v = v * w[i] + w[${width / 4} + i];`}
    ${block === undefined ? "" : `let place = group.x * ${MOVES / 4} + ${block * 3 * FLOW / 4} + i; v = v * (1 + moves[place + ${FLOW / 4}]) + moves[place];`}
    o[row + i] = v;
  }
}` });
const MOVES = (6 * 3 + 2) * FLOW;

const TURN = `
fn turn(v: vec4f, position: u32, i: u32) -> vec4f { // i: 0 to 15 in a head
  let angle = f32(position) * exp(vec2f(f32(2 * i), f32(2 * i + 1)) * (-log(10000.0) / 32)); let c = cos(angle); let s = sin(angle);
  return vec4f(v.xz * c - v.yw * s, v.xz * s + v.yw * c).xzyw;
}`;
// The cache of a layer: for each head the voice, then for each text and head its own rows. A row is a key and a value.
const CACHE = `
struct Item { row: u32, position: u32 }
fn mine(item: Item, head: u32) -> u32 { return ${HEADS * VOICE} + (item.row * ${HEADS} + head) * ${OWN} + item.position; }`;
const remember = {
  at: rows => [4, rows],
  code: `enable f16; ${TURN} ${CACHE}
@group(0) @binding(0) var<storage, read> a: array<vec4f>;
@group(0) @binding(1) var<storage, read> items: array<Item>;
@group(0) @binding(2) var<storage, read_write> cache: array<array<vec4<f16>, 32>>;
@group(0) @binding(3) var<storage, read_write> queries: array<vec4f>;
@compute @workgroup_size(64) fn main(@builtin(global_invocation_id) at: vec3u) {
  let item = items[at.y]; let head = at.x / 16; let i = at.x % 16; let source = at.y * 768 + at.x; let row = mine(item, head);
  queries[at.y * 256 + at.x] = turn(a[source], ${VOICE} + item.position, i);
  cache[row][i] = vec4<f16>(turn(a[source + 256], ${VOICE} + item.position, i));
  cache[row][16 + i] = vec4<f16>(a[source + 512]);
}` };
/** Eight heads for each group; eight invocations share what a head looks back at. Shares are relative to the best score so far. */
const attend = {
  at: rows => [2, rows],
  code: `enable f16; ${CACHE}
@group(0) @binding(0) var<storage, read> queries: array<vec4f>;
@group(0) @binding(1) var<storage, read> items: array<Item>;
@group(0) @binding(2) var<storage, read> cache: array<array<vec4<f16>, 32>>;
@group(0) @binding(3) var<storage, read_write> o: array<vec4f>;
var<workgroup> tops: array<vec2f, 64>;
var<workgroup> sums: array<array<vec4<f16>, 16>, 64>;
@compute @workgroup_size(64) fn main(@builtin(local_invocation_index) me: u32, @builtin(workgroup_id) group: vec3u) {
  let local = me / 8; let head = group.x * 8 + local; let part = me % 8; let item = items[group.y];
  let query = group.y * 256 + head * 16; let own = mine(Item(item.row, 0), head); let all = ${VOICE} + item.position + 1;
  var q: array<vec4f, 16>; var sum: array<vec4f, 16>;
  for (var i = 0u; i < 16; i++) { q[i] = queries[query + i]; }
  var top = -1e9; var total = 0.0;
  for (var j = all * part / 8; j < all * (part + 1) / 8; j++) {
    let row = select(own + j - ${VOICE}, head * ${VOICE} + j, j < ${VOICE});
    var score = 0.0;
    for (var i = 0u; i < 16; i++) { score += dot(q[i], vec4f(cache[row][i])); }
    score /= 8;
    let best = max(top, score); let old = exp(max(top - best, -80)); let share = exp(max(score - best, -80));
    top = best; total = total * old + share;
    for (var i = 0u; i < 16; i++) { sum[i] = sum[i] * old + share * vec4f(cache[row][16 + i]); }
  }
  tops[me] = vec2f(top, total);
  for (var i = 0u; i < 16; i++) { sums[me][i] = vec4<f16>(sum[i] / total); }
  workgroupBarrier();
  var best = -1e9; total = 0;
  for (var p = 0u; p < 8; p++) { best = max(best, tops[local * 8 + p].x); }
  var out = array<vec4f, 2>();
  for (var p = 0u; p < 8; p++) {
    let other = local * 8 + p; let share = exp(max(tops[other].x - best, -80)) * tops[other].y;
    total += share;
    out[0] += share * vec4f(sums[other][part * 2]); out[1] += share * vec4f(sums[other][part * 2 + 1]);
  }
  o[query + part * 2] = out[0] / total; o[query + part * 2 + 1] = out[1] / total;
}` };
/** The frame is the noise and the direction the flow gives. */
const finish = {
  at: () => [1],
  code: `
struct Item { row: u32, position: u32 }
@group(0) @binding(0) var<storage, read> noise: array<vec4f>;
@group(0) @binding(1) var<storage, read> direction: array<vec4f>;
@group(0) @binding(2) var<storage, read> end: array<vec4f>;
@group(0) @binding(3) var<storage, read_write> frame: u32;
@group(0) @binding(4) var<storage, read_write> latents: array<vec4f>;
@group(0) @binding(5) var<storage, read_write> made: array<vec4f>;
@group(0) @binding(6) var<storage, read_write> items: array<Item>;
@compute @workgroup_size(1) fn main() {
  for (var r = 0u; r < ${ROWS}; r++) {
    let to = (frame * ${ROWS} + r) * 9;
    for (var i = 0u; i < 8; i++) { let v = noise[r * 8 + i] + direction[r * 8 + i]; latents[r * 8 + i] = v; made[to + i] = v; }
    made[to + 8] = end[r * 2];
    items[r].position = min(items[r].position + 1, ${OWN - 1});
  }
  frame++;
}` };
const pick = {
  at: () => [1],
  code: `
@group(0) @binding(0) var<storage, read> all: array<vec4f>;
@group(0) @binding(1) var<storage, read> frame: u32;
@group(0) @binding(2) var<storage, read_write> noise: array<vec4f>;
@compute @workgroup_size(${ROWS * 8}) fn main(@builtin(local_invocation_index) i: u32) { noise[i] = all[frame * ${ROWS * 8} + i]; }` };

// ---------------------------------------------------------------- shaders of the decoder, all in half precision

const EIGHT = [0, 1, 2, 3, 4, 5, 6, 7];
/** layer.comp: a row looks at the last `taps` steps and makes `ratio` steps. Numbers lie four channels wide, one time step after the other. */
const layer = ({ taps, from, to, ratio = 1, mode }) => {
  const sound = mode === "sound", outputs = to.width * ratio, panels = Math.ceil(outputs / 8), height = from.rows + from.before, made = to.rows + to.before;
  const elu = v => `select(exp(min(${v}, vec4h())) - 1, ${v}, ${v} > vec4h())`;
  const side = (v, at) => `
    ${mode === "elu, keep" ? `plain[${at}] = ${v};` : ""}
    ${mode.startsWith("add") ? `${v} += plain[${at}];` : ""}
    ${mode === "gelu" ? `{ let u = clamp(${v}, vec4h(-8), vec4h(8)); ${v} = ${v} / (1 + exp(clamp(-1.5957691h * (u + 0.044715h * u * u * u), vec4h(-10), vec4h(10)))); }` : ""}
    ${["elu", "elu, keep", "add, elu"].includes(mode) ? `${v} = ${elu(v)};` : ""}
    ${mode === "add" ? "plain" : "o"}[${at}] = ${v};`;
  const plain = mode === "elu, keep" || mode.startsWith("add");
  return {
    at: (rows = from.rows) => sound ? [Math.ceil(panels / 8), rows / 512] : [Math.ceil(panels / 8), Math.ceil(rows / 64)],
    code: `enable f16;
@group(0) @binding(0) var<storage, read> a: array<vec4h>;
@group(0) @binding(1) var<storage, read> w: array<vec4h>;
${mode === "add" ? "" : `@group(0) @binding(2) var<storage, read_write> o: array<${sound ? "vec4f" : "vec4h"}>;`}
${plain ? "@group(0) @binding(3) var<storage, read_write> plain: array<vec4h>;" : ""}
@compute @workgroup_size(8, 8) fn main(@builtin(global_invocation_id) at: vec3u, @builtin(workgroup_id) group: vec3u) {
  ${sound ? "let row = (at.y * 8 + at.x) * 8; let panel = 0u;" : "let row = at.y * 8; let panel = at.x;"}
  if (panel >= ${panels}) { return; }
  let tile = group.z;
  var by = panel * ${(taps * from.width + 1) * 2};
  ${EIGHT.map(r => `var l${r} = w[by]; var r${r} = w[by + 1];`).join(" ")}
  by += 2;
  for (var tap = 0u; tap < ${taps}; tap++) {
    var step = tile * ${height * from.width / 4} + ${from.before - taps + 1} + tap + row;
    for (var c = 0u; c < ${from.width / 4}; c++) {
      ${EIGHT.map(i => `let w${i} = w[by + ${i}];`).join(" ")}
      ${EIGHT.map(r => `{ let x = a[step + ${r}]; ${["x", "y", "z", "w"].map((c, i) => `l${r} = fma(x.${c.repeat(4)}, w${i * 2}, l${r}); r${r} = fma(x.${c.repeat(4)}, w${i * 2 + 1}, r${r});`).join(" ")} }`).join("\n      ")}
      step += ${height}; by += 8;
    }
  }
  ${sound ? `let to = (tile * ${made} + row) / 4;
  o[to] = vec4f(vec4h(l0.x, l1.x, l2.x, l3.x)); o[to + 1] = vec4f(vec4h(l4.x, l5.x, l6.x, l7.x));`
    : `let first = tile * ${made * to.width / 4} + panel * 8 % ${to.width} / 4 * ${made} + ${to.before} + panel * 8 / ${to.width} + row * ${ratio};
  ${EIGHT.map(r => `{ let to = first + ${r * ratio}; ${side("l" + r, "to")} ${side("r" + r, "to + " + made)} }`).join("\n")}`}
}` };
};
const HALF = `enable f16;
@group(0) @binding(0) var<storage, read> a: array<vec4h>;`;
/** From frames to steps: each frame reaches over 32 steps, half of them those of the next frame. */
const spread = {
  at: frames => [2, frames],
  code: `${HALF}
@group(0) @binding(1) var<storage, read> up: array<vec4h>;
@group(0) @binding(2) var<storage, read_write> o: array<vec4h>;
@compute @workgroup_size(64) fn main(@builtin(global_invocation_id) at: vec3u) {
  let d = at.x; let frame = at.y;
  let now = a[frame + d * ${MOST}]; let before = select(vec4h(), a[max(frame, 1) - 1 + d * ${MOST}], frame > 0);
  for (var j = 0u; j < 16; j++) { o[d * ${ROOM} + frame * 16 + j] = now * up[j * 128 + d] + before * up[(16 + j) * 128 + d]; }
}` };
const evenOut = {
  at: rows => [Math.ceil(rows / 64)],
  code: `${HALF}
@group(0) @binding(1) var<storage, read> w: array<vec4h>;
@group(0) @binding(2) var<storage, read_write> o: array<vec4h>;
@compute @workgroup_size(64) fn main(@builtin(global_invocation_id) at: vec3u) {
  let row = at.x; var sum = 0.0; var squares = 0.0;
  for (var i = 0u; i < 128; i++) { let x = vec4f(a[row + i * ${ROOM}]); sum += dot(x, vec4f(1)); squares += dot(x, x); }
  let mean = sum / 512; let by = inverseSqrt(squares / 512 - mean * mean + 1e-5);
  for (var i = 0u; i < 128; i++) { o[row + i * ${ROOM}] = vec4h((vec4f(a[row + i * ${ROOM}]) - mean) * by * vec4f(w[i]) + vec4f(w[128 + i])); }
}` };
/** turn.comp: for each step and head the key and the value; the queries come after all of those. */
const turnSteps = {
  at: rows => [2, Math.ceil(rows / 8)],
  code: `${HALF} ${TURN}
@group(0) @binding(1) var<storage, read_write> o: array<vec4h>;
@compute @workgroup_size(8, 8) fn main(@builtin(global_invocation_id) at: vec3u) {
  let row = at.y; let i = at.x;
  for (var h = 0u; h < 8; h++) {
    o[${ROOM * 256} + row * 128 + h * 16 + i] = vec4h(turn(vec4f(a[row + (h * 16 + i) * ${ROOM}]), row, i));
    o[row * 256 + h * 32 + i] = vec4h(turn(vec4f(a[row + (128 + h * 16 + i) * ${ROOM}]), row, i));
    o[row * 256 + h * 32 + 16 + i] = a[row + (256 + h * 16 + i) * ${ROOM}];
  }
}` };
/** attend.comp: each invocation takes two rows of one head over the last 250 rows. */
const attendSteps = {
  at: rows => [1, Math.ceil(rows / 16)],
  code: `${HALF}
@group(0) @binding(1) var<storage, read_write> o: array<vec4h>;
@compute @workgroup_size(8, 8) fn main(@builtin(global_invocation_id) at: vec3u, @builtin(workgroup_id) group: vec3u) {
  let head = at.x * 16; let row = i32(at.y) * 2; let last = vec2i(row, row + 1); let first = last - 249;
  var q0: array<vec4h, 16>; var q1: array<vec4h, 16>; var sum0: array<vec4h, 16>; var sum1: array<vec4h, 16>;
  for (var i = 0u; i < 16; i++) { q0[i] = a[${ROOM * 256} + u32(row) * 128 + head + i]; q1[i] = a[${ROOM * 256} + u32(row + 1) * 128 + head + i]; }
  var top = vec2f(-1e9); var all = vec2f();
  for (var j = max(0, i32(group.y) * 16 - 249); j <= row + 1; j++) { // the whole group walks over the same rows
    let key = u32(j) * 256 + head * 2;
    var score = vec2f();
    for (var i = 0u; i < 16; i++) { let k = a[key + i]; score += vec2f(vec2h(dot(q0[i], k), dot(q1[i], k))); }
    let there = (vec2i(j) >= first) & (vec2i(j) <= last);
    score = select(vec2f(-1e9), score / 8, there);
    let best = max(top, score); let old = exp(max(top - best, vec2f(-80))); let share = select(vec2f(), exp(max(score - best, vec2f(-80))), there);
    top = best; all = all * old + share;
    let o0 = f16(old.x); let o1 = f16(old.y); let s0 = f16(share.x); let s1 = f16(share.y);
    for (var i = 0u; i < 16; i++) { let v = a[key + 16 + i]; sum0[i] = sum0[i] * o0 + v * s0; sum1[i] = sum1[i] * o1 + v * s1; }
  }
  for (var i = 0u; i < 16; i++) {
    o[u32(row) + (head + i) * ${ROOM}] = sum0[i] * f16(1 / all.x);
    o[u32(row) + 1 + (head + i) * ${ROOM}] = sum1[i] * f16(1 / all.y);
  }
}` };
/** cut.comp: the steps of each tile with those before it, and silence where there are none. */
const cut = {
  at: () => [(STEPS + BEFORE) / 8, MIMI / 32],
  code: `${HALF}
@group(0) @binding(1) var<storage, read> tiles: array<vec4i>; // first step, steps, steps before
@group(0) @binding(2) var<storage, read_write> o: array<vec4h>;
@compute @workgroup_size(8, 8) fn main(@builtin(global_invocation_id) at: vec3u, @builtin(workgroup_id) group: vec3u) {
  let step = i32(at.x) - ${BEFORE}; let tile = tiles[group.z]; let there = step >= -tile.z && step < tile.y;
  o[(group.z * ${MIMI / 4} + at.y) * ${STEPS + BEFORE} + at.x] = select(vec4h(), a[i32(at.y) * ${ROOM} + max(0, tile.x + step)], there);
}` };

// ----------------------------------------------------------------

/** A chip that can do it, or null: real, with half precision. */
export async function findGraphics() {
  const adapter = await globalThis.navigator?.gpu?.requestAdapter({ powerPreference: "high-performance" }).catch(() => null);
  if (!adapter?.features.has("shader-f16") || adapter.info?.isFallbackAdapter) return null;
  return adapter.requestDevice({ requiredFeatures: ["shader-f16"] }).catch(() => null);
}

function gaussian() {
  return Math.sqrt(-2 * Math.log(1 - Math.random())) * Math.cos(2 * Math.PI * Math.random());
}

export class Graphics {
  /** `file`: the bytes of the weights. */
  static async load(device, file, encode) {
    const engine = new Graphics();
    Object.assign(engine, { device, encode, waiting: [], rows: Array(ROWS).fill(null), trips: 0, together: ROWS });
    const length = new DataView(file.buffer, file.byteOffset).getUint32(0, true);
    const index = JSON.parse(new TextDecoder().decode(file.subarray(4, 4 + length)));
    engine.part = name => file.subarray(4 + length + index[name][0], 4 + length + index[name][0] + index[name][1]);
    device.pushErrorScope("validation");
    device.pushErrorScope("out-of-memory");
    await engine.build();
    for (let i = 0; i < 2; i++) { const error = await device.popErrorScope(); if (error) throw new Error(error.message); }
    engine.text = new Uint16Array(engine.part("text").slice().buffer);
    engine.bos = new Float32Array(engine.part("bos").slice().buffer);
    await engine.prove();
    delete engine.part; // lets go of the file
    return engine;
  }

  /** Not every chip and driver computes what it should: tries a short example and compares it with the original model. */
  async prove() {
    const numbers = name => new Float32Array(this.part(name).slice().buffer);
    const close = (name, want, got) => {
      let signal = 0, error = 0;
      want.forEach((v, i) => { signal += v * v; error += (v - got[i]) ** 2; });
      if (!(error < signal / 100)) throw new Error(`The graphics chip gives a wrong ${name}`); // 20 dB; it should be near 40
    };
    const tokens = [...numbers("check.tokens")].filter((id, i) => id || !i), direction = numbers("check.direction"), frames = numbers("check.frames"), sound = numbers("check.sound");
    let took;
    for (const row of [0, ROWS - 1]) {
      const start = performance.now();
      this.hear(row, tokens);
      close("frame", direction, (await this.frames(new Float32Array(ROWS * FRAMES * LATENT))).subarray(row * 36, row * 36 + LATENT));
      took = performance.now() - start; // the second time: the first one also warms up
    }
    if (took > FRAMES * 80) throw Object.assign(new Error(`The graphics chip is too slow: ${Math.round(took)} ms`), { slow: true }); // a frame is 80 ms of sound
    const made = await this.decode(Array.from({ length: frames.length / LATENT }, (_, i) => frames.subarray(i * LATENT, (i + 1) * LATENT)));
    close("sound", sound.subarray(STEP, made.length), made.subarray(STEP));
  }

  buffer(bytes, usage = 0) {
    return this.device.createBuffer({ size: Math.ceil(bytes / 16) * 16, usage: GPUBufferUsage.STORAGE | GPUBufferUsage.COPY_DST | usage });
  }
  weights(name) {
    const bytes = this.part(name), made = this.buffer(bytes.length);
    this.device.queue.writeBuffer(made, 0, bytes);
    return made;
  }

  async compile(code) {
    const module = this.device.createShaderModule({ code });
    try { return await this.device.createComputePipelineAsync({ layout: "auto", compute: { module, entryPoint: "main" } }); } catch (error) {
      const { messages } = await module.getCompilationInfo();
      throw new Error([error.message, ...messages.slice(0, 3).map(m => `${m.lineNum}: ${m.message} | ${code.split("\n")[m.lineNum - 1]?.slice(0, 120)}`)].join("\n"));
    }
  }

  /** Compiles all shaders without weights or memory, so the page knows before the download that this chip takes them. */
  static async probe(device) {
    const engine = new Graphics(), real = name => device[name].bind(device);
    engine.part = () => new Uint8Array(16);
    engine.device = { createShaderModule: real("createShaderModule"), createComputePipelineAsync: real("createComputePipelineAsync"),
      createBuffer: () => null, createBindGroup: () => null, queue: { writeBuffer() {} } };
    await engine.build();
  }

  async build() {
    const compiled = new Map(), started = [];
    /** One use of a shader. Buffers in the order of its bindings; null for a binding it does not have. */
    const pass = (list, shader, buffers) => {
      const made = { at: shader.at };
      list.push(made);
      if (!compiled.has(shader.code)) compiled.set(shader.code, this.compile(shader.code));
      started.push(compiled.get(shader.code).then(pipeline => {
        made.pipeline = pipeline;
        made.group = this.device.createBindGroup({ layout: pipeline.getBindGroupLayout(0),
          entries: buffers.flatMap((buffer, binding) => buffer ? [{ binding, resource: { buffer } }] : []) });
      }));
    };
    this.buildSpeech(pass);
    this.buildSound(pass);
    await Promise.all(started);
  }

  buildSpeech(pass) {
    const floats = (rows, width, usage) => this.buffer(rows * width * 4, usage);
    const x = this.x = floats(TOKENS, WIDTH), y = floats(TOKENS, WIDTH), wide = floats(TOKENS, WIDTH * 4), queries = floats(TOKENS, WIDTH);
    this.latents = floats(ROWS, LATENT);
    this.items = this.buffer(ROWS * 8), this.tokens = this.buffer(TOKENS * 8);
    this.device.queue.writeBuffer(this.items, 0, Uint32Array.from({ length: ROWS * 2 }, (_, i) => i % 2 ? 0 : i / 2)); // an empty row writes only to its own cache
    this.noise = floats(ROWS * FRAMES, LATENT), this.frame = this.buffer(16);
    this.made = floats(ROWS * FRAMES, 36, GPUBufferUsage.COPY_SRC);
    const times = (list, name, options, from, to, extra) =>
      pass(list, product(options), [from, this.weights(name), this.weights(name + ".facts"), to, extra]);
    const first = [], common = [], prefill = [], frame = [], last = [];
    times(first, "input", { inputs: LATENT, outputs: WIDTH, half: true }, this.latents, x);
    const add = { act: "v += o[to];" }, big = { width: WIDTH, epsilon: 1e-5 };
    for (let l = 0; l < LAYERS; l++) {
      const name = "lm." + l, list = [];
      pass(list, norm(big), [x, y, this.weights(name + ".norm1")]);
      times(list, name + ".in", { inputs: WIDTH, outputs: WIDTH * 3 }, y, wide);
      prefill.push(...list), frame.push(...list);
      const cache = this.buffer(HEADS * (VOICE + ROWS * OWN) * 256);
      this.device.queue.writeBuffer(cache, 0, this.part("voice." + l));
      for (const [to, items] of [[prefill, this.tokens], [frame, this.items]]) {
        pass(to, remember, [wide, items, cache, queries]);
        pass(to, attend, [queries, items, cache, y]);
      }
      const rest = [];
      times(rest, name + ".out", { inputs: WIDTH, outputs: WIDTH, ...add }, y, x);
      pass(rest, norm(big), [x, y, this.weights(name + ".norm2")]);
      times(rest, name + ".linear1", { inputs: WIDTH, outputs: WIDTH * 4, act: GELU }, y, wide);
      times(rest, name + ".linear2", { inputs: WIDTH * 4, outputs: WIDTH, ...add }, wide, x);
      prefill.push(...rest), frame.push(...rest);
    }
    const c = floats(ROWS, FLOW), noise = floats(ROWS, LATENT), h = floats(ROWS, FLOW), g = floats(ROWS, FLOW), k = floats(ROWS, FLOW);
    const moves = floats(ROWS, MOVES), direction = floats(ROWS, LATENT), end = floats(ROWS, 8);
    pass(last, norm(big), [x, y, this.weights("norm")]);
    times(last, "eos", { inputs: WIDTH, outputs: 1, half: true }, y, end);
    times(last, "flow.cond", { inputs: WIDTH, outputs: FLOW, act: SILU }, y, c);
    times(last, "flow.ada", { inputs: FLOW, outputs: MOVES }, c, moves);
    pass(last, pick, [this.noise, this.frame, noise]);
    times(last, "flow.input", { inputs: LATENT, outputs: FLOW, half: true }, noise, h);
    const small = { width: FLOW, epsilon: 1e-6 };
    for (let block = 0; block < 6; block++) {
      const name = "flow." + block;
      pass(last, norm({ ...small, block }), [h, g, this.weights(name + ".norm"), moves]);
      times(last, name + ".a", { inputs: FLOW, outputs: FLOW, act: SILU }, g, k);
      times(last, name + ".b", { inputs: FLOW, outputs: FLOW, extra: "@group(0) @binding(4) var<storage, read> moves: array<vec4f>;",
        act: `v = o[to] + v * moves[item * ${MOVES / 4} + ${(block * 3 + 2) * FLOW / 4} + column];` }, k, h, moves);
    }
    pass(last, norm({ ...small, block: 6, plain: true }), [h, g, null, moves]);
    times(last, "flow.final", { inputs: FLOW, outputs: LATENT }, g, direction);
    pass(last, finish, [noise, direction, end, this.frame, this.latents, this.made, this.items]);
    this.prefill = prefill, this.step = [...first, ...frame, ...last];
  }

  buildSound(pass) {
    const rows = (count, width, before = 0, tiles = 1) => ({ rows: count, width, before, buffer: this.buffer((count + before) * width * tiles * 2) });
    const add = (list, name, taps, from, to, mode, plain, ratio) =>
      pass(list, layer({ taps, from, to, ratio, mode }), [from.buffer, this.weights(name), mode === "add" ? null : to.buffer, plain?.buffer]);
    const look = this.look = [], tile = this.tile = [];
    this.latent = rows(MOST, LATENT);
    const opened = rows(MOST, MIMI), steps = rows(ROOM, MIMI), even = rows(ROOM, MIMI), three = rows(ROOM, MIMI * 3), wide = rows(ROOM, MIMI * 4);
    const turned = this.buffer(ROOM * MIMI * 3 * 2);
    this.open = [];
    add(this.open, "open", 1, this.latent, opened, "plain");
    pass(this.open, spread, [opened.buffer, this.weights("up"), steps.buffer]);
    for (let l = 0; l < 2; l++) {
      const name = "mimi." + l;
      pass(look, evenOut, [steps.buffer, this.weights(name + ".norm1"), even.buffer]);
      add(look, name + ".in", 1, even, three, "plain");
      pass(look, turnSteps, [three.buffer, turned]);
      pass(look, attendSteps, [turned, even.buffer]);
      add(look, name + ".out", 1, even, steps, "add", steps);
      pass(look, evenOut, [steps.buffer, this.weights(name + ".norm2"), even.buffer]);
      add(look, name + ".linear1", 1, even, wide, "gelu");
      add(look, name + ".linear2", 1, wide, steps, "add", steps);
    }
    const tiled = (count, width) => rows(count, width, BEFORE, TILES);
    this.places = this.buffer(TILES * 16);
    const source = tiled(STEPS, MIMI);
    pass(tile, cut, [steps.buffer, this.places, source.buffer]);
    let from = tiled(STEPS, MIMI);
    add(tile, "sea.0", 7, source, from, "elu");
    for (const [i, ratio] of [6, 5, 4].entries()) {
      const count = from.rows * ratio, width = from.width / 2, wide = "sea." + (2 + 3 * i), rest = "sea." + (3 + 3 * i);
      const next = tiled(count, width), plain = tiled(count, width), half = tiled(count, width / 2), sum = tiled(count, width);
      add(tile, wide, 2, from, next, "elu, keep", plain, ratio);
      add(tile, rest + ".a", 3, next, half, "elu");
      add(tile, rest + ".b", 1, half, sum, "add, elu", plain);
      from = sum;
    }
    this.sound = this.buffer(TILES * STEPS * STEP * 4, GPUBufferUsage.COPY_SRC);
    add(tile, "sea.11", 3, from, { rows: STEPS * STEP, width: 1, before: 0, buffer: this.sound }, "sound");
  }

  run(pass, list, rows, z = 1) {
    for (const { pipeline, group, at } of list) {
      const [x, y = 1] = at(rows);
      pass.setPipeline(pipeline);
      pass.setBindGroup(0, group);
      pass.dispatchWorkgroups(x, y, z);
    }
  }
  /** Sends what `fill` encodes. */
  send(fill) {
    const encoder = this.device.createCommandEncoder();
    fill(encoder);
    this.device.queue.submit([encoder.finish()]);
  }
  async read(buffer, bytes) {
    await buffer.mapAsync(GPUMapMode.READ);
    const data = new Float32Array(buffer.getMappedRange(0, bytes).slice());
    buffer.destroy();
    return data;
  }
  landing(bytes) { return this.device.createBuffer({ size: bytes, usage: GPUBufferUsage.MAP_READ | GPUBufferUsage.COPY_DST }); }

  /** Speaks one text; several at once share the chip. `alive` is asked now and then; false stops and returns null. */
  speak(raw, alive = () => true) {
    const { text, tail } = prepare(raw);
    const ids = this.encode(text).slice(0, OWN - MOST - 1);
    return new Promise((done, fail) => {
      this.waiting.push({ ids, tail, alive, done, fail, frames: [], end: Infinity,
        limit: Math.min(Math.ceil((ids.length / 3 + 2) * 12.5), MOST) });
      this.go();
    });
  }

  go() {
    for (let r = 0; r < ROWS; r++) {
      if (this.rows[r] && !this.rows[r].alive()) { this.rows[r].done(null); this.rows[r] = null; }
      while (!this.rows[r] && this.waiting.length) {
        const job = this.waiting.shift();
        if (!job.alive()) { job.done(null); continue; }
        this.rows[r] = job;
        this.hear(r, job.ids);
      }
    }
    while (this.trips < TRIPS && this.rows.some(Boolean)) this.trip();
  }
  /** Takes in the text of a row. */
  hear(row, ids) {
    const queue = this.device.queue;
    for (let at = 0; at < ids.length; at += TOKENS) {
      const some = ids.slice(at, at + TOKENS), x = new Float32Array(some.length * WIDTH);
      some.forEach((id, i) => { for (let d = 0; d < WIDTH; d++) x[i * WIDTH + d] = float(this.text[id * WIDTH + d]); });
      queue.writeBuffer(this.x, 0, x);
      queue.writeBuffer(this.tokens, 0, Uint32Array.from(some.flatMap((_, i) => [row, at + i])));
      this.send(encoder => { const pass = encoder.beginComputePass(); this.run(pass, this.prefill, some.length); pass.end(); });
    }
    queue.writeBuffer(this.items, row * 8, Uint32Array.of(row, ids.length));
    queue.writeBuffer(this.latents, row * LATENT * 4, this.bos);
  }
  /** FRAMES frames for each row, from `noise`: 36 numbers each, the frame and how sure the model is that the text has ended. */
  frames(noise) {
    const bytes = ROWS * FRAMES * 36 * 4, landing = this.landing(bytes);
    this.device.queue.writeBuffer(this.noise, 0, noise);
    this.device.queue.writeBuffer(this.frame, 0, Uint32Array.of(0));
    this.send(encoder => {
      const pass = encoder.beginComputePass();
      for (let f = 0; f < FRAMES; f++) this.run(pass, this.step, ROWS);
      pass.end();
      encoder.copyBufferToBuffer(this.made, 0, landing, 0, bytes);
    });
    return this.read(landing, bytes);
  }
  /** Makes the next frames, and gives finished texts to the decoder. */
  async trip() {
    const rows = [...this.rows];
    this.trips++;
    try {
      const made = await this.frames(Float32Array.from({ length: ROWS * FRAMES * LATENT }, () => gaussian() * Math.sqrt(TEMPERATURE)));
      for (const [r, job] of rows.entries()) {
        if (!job || this.rows[r] !== job) continue; // empty, or done since
        for (let f = 0; f < FRAMES && this.rows[r]; f++) {
          const at = (f * ROWS + r) * 36, count = job.frames.length;
          if (count >= MIN_FRAMES && job.end === Infinity && made[at + 32] > EOS_THRESHOLD) job.end = count + job.tail;
          if (count < job.end) job.frames.push(made.slice(at, at + LATENT));
          if (count >= job.end || job.frames.length >= job.limit) {
            this.rows[r] = null;
            this.decode(job.frames).then(job.done, job.fail);
          }
        }
      }
    } catch (error) {
      for (const job of [...this.rows, ...this.waiting]) job?.fail(error);
      this.rows.fill(null), this.waiting = [];
    }
    this.trips--;
    this.go();
  }

  /** From the frames of a text to its samples. */
  async decode(frames) {
    const steps = frames.length * 16, queue = this.device.queue;
    const latent = new Uint16Array(MOST * LATENT);
    frames.forEach((frame, f) => frame.forEach((v, d) => { latent[((d >> 2) * MOST + f) * 4 + d % 4] = half(v); }));
    queue.writeBuffer(this.latent.buffer, 0, latent);
    this.send(encoder => {
      const pass = encoder.beginComputePass();
      this.run(pass, this.open, frames.length);
      this.run(pass, this.look, steps);
      pass.end();
    });
    const landing = this.landing(steps * STEP * 4);
    for (let at = 0; at < steps;) {
      const tiles = [], copies = [];
      while (tiles.length < TILES && at < steps) { // a tile starts with the last steps of the one before; the first needs none
        const from = at ? at - WARM : 0, to = Math.min(steps, from + STEPS);
        copies.push([(tiles.length * STEPS + at - from) * STEP * 4, at * STEP * 4, (to - at) * STEP * 4]);
        tiles.push([from, to - from, Math.min(from, BEFORE), 0]);
        at = to;
      }
      queue.writeBuffer(this.places, 0, Int32Array.from(tiles.flat()));
      this.send(encoder => {
        const pass = encoder.beginComputePass();
        this.run(pass, this.tile, undefined, tiles.length);
        pass.end();
        for (const [from, to, bytes] of copies) encoder.copyBufferToBuffer(this.sound, from, landing, to, bytes);
      });
    }
    const samples = await this.read(landing, steps * STEP * 4);
    for (let i = 0; i < Math.min(STEP, samples.length); i++) samples[i] *= i / (STEP - 1);
    return samples;
  }
}

const scratch = new DataView(new ArrayBuffer(4));
function float(h) {
  const exponent = h >> 10 & 31, fraction = h & 1023, sign = h & 0x8000 ? -1 : 1;
  return exponent ? sign * (1 + fraction / 1024) * 2 ** (exponent - 15) : sign * fraction * 2 ** -24;
}
function half(v) { // rounds; what is too small becomes 0
  scratch.setFloat32(0, v);
  const bits = scratch.getUint32(0), sign = bits >> 16 & 0x8000, rest = (bits & 0x7fffffff) - 0x38000000 + 0x1000 >> 13;
  return rest < 0x400 ? sign : sign | Math.min(rest, 0x7bff);
}
