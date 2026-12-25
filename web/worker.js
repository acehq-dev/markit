import init, * as wasm from './pkg/markit_wasm.js';
import { createMarkitCore } from './render-core.js';
export { decodeWebPatch } from './render-core.js';

let memory, grammarMemory;
const ready = init().then(exports => { memory = exports.memory; });
let grammarModule;
const grammar = () => grammarModule ??= import('./pkg-grammars/markit_wasm.js').then(async module => {
  grammarMemory = (await module.default()).memory;
  return module;
}).catch(error => { grammarModule = undefined; throw error; });
const core = createMarkitCore(wasm, grammar);
const bytes = memory => memory?.buffer.byteLength ?? 0;
/** Diagnostics for tests and benchmarks: live streams and Wasm linear memory. */
self.markitStats = () => ({ streams: core.streams(), lineHighlighters: core.highlighters(), wasmMemory: bytes(memory), grammarMemory: bytes(grammarMemory) });
/** Wasm memory the page would get back by replacing this worker. A line highlighter has its text
 * nowhere else, so while one lives the answer is none. */
const held = () => core.highlighters() ? 0 : bytes(memory) + bytes(grammarMemory);

self.onmessage = async ({ data }) => {
  const { id } = data;
  try {
    await ready;
    const answer = await core.handle(data);
    if (answer) self.postMessage({ id, result: answer.result, held: held() }, answer.transfers);
  } catch (error) {
    self.postMessage({ id, error: String(error?.message ?? error), code: error?.code, held: held() });
  }
};
