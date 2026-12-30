// What Cloudflare runs. (worker.js stays free of Cloudflare's own modules, so the tests can load it.)
export { default } from "./worker.js";
export { Speaker } from "./speaker.js";
