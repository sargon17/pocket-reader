// Turns the card into a PNG, which is what chat apps accept.
import { initWasm, Resvg } from "@resvg/resvg-wasm";
import wasm from "@resvg/resvg-wasm/index_bg.wasm";
import bold from "./card/bold.ttf";
import medium from "./card/medium.ttf";

let ready;
export async function draw(svg) {
  await (ready ??= initWasm(wasm));
  const card = new Resvg(svg, { font: { fontBuffers: [new Uint8Array(bold), new Uint8Array(medium)], defaultFontFamily: "Card" } });
  try { return card.render().asPng(); } finally { card.free(); }
}
