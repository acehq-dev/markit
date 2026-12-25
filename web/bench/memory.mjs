// What the engine holds in a page, step by step, in headless Chromium (Linux only: it reads /proc).
//
//   ./scripts/build-web.sh
//   CHROMIUM_PATH=/usr/bin/chromium node web/bench/memory.mjs [--roots web,/another/web] [--rounds 2] [--idle 10] [--json]
//
// Each root is a directory laid out like `web`, served on its own port. They alternate within a
// round, and the report is the median over the rounds. Every column is one fresh browser, so memory
// adds up from step to step.
//
// private: memory only the page's process has, in RAM or swap, in MB. wasm: linear memory of both
// modules. heap: JavaScript heap of the page and its worker after a collection. cpu: milliseconds of
// processor time the whole process took for the step, which a busy machine disturbs less than `ms`.
//
// Every reading follows a forced collection. A page that forces none also holds copies of each Wasm
// file that was compiled while it downloaded, until its worker next collects; compiling from the
// whole file's bytes avoids them.
//
// It speaks to the browser itself rather than through Playwright, which tracks network traffic: then
// Chromium keeps every response in the page's process, and each Wasm file counts twice more.
import { spawn } from 'node:child_process';
import { mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const arg = (name, fallback) => { const at = process.argv.indexOf(`--${name}`); return at === -1 ? fallback : process.argv[at + 1]; };
const web = fileURLToPath(new URL('..', import.meta.url)), repository = fileURLToPath(new URL('../..', import.meta.url));
const roots = arg('roots', web).split(',').map(root => resolve(root));
const rounds = Number(arg('rounds', 2)), idle = Number(arg('idle', 10));
const MB = 1048576, sleep = ms => new Promise(done => setTimeout(done, ms));
const read = path => readFileSync(repository + path, 'utf8');

const message = '# Result\n\nThe **parser** now keeps `one` buffer. See [the notes](https://example.com).\n\n- first\n- second\n\n```ts\nconst answer = 42;\n```\n\nInline $x^2$ too.\n';
const section = index => `## Part ${index}\n\n${message}\n| a | b |\n| --- | --- |\n| ${index} | two |\n\n${'A sentence that a reader could find in a long report. '.repeat(12)}\n\n`;
const long = () => { let text = ''; for (let index = 0; text.length < 1.4 * MB; index++) text += section(index); return text; };
const python = 'import os\nfrom dataclasses import dataclass\n\n@dataclass\nclass Item:\n    """One row."""\n    name: str\n    size: int = 0\n\n    def label(self) -> str:\n        return f"{self.name}: {self.size:>8}"\n\nasync def load(path, *, limit=None):\n    items = [Item(entry.name, entry.stat().st_size) for entry in os.scandir(path)]\n    # Largest first.\n    return sorted(items, key=lambda item: -item.size)[:limit]\n\n';
const files = {
  TypeScript: ['ts', read('web/index.d.ts') + read('examples/react-native/src/bench.ts')],
  TSX: ['tsx', read('examples/react-native/src/Demo.tsx') + read('examples/react-native/src/Scrolling.tsx')],
  Python: ['python', python.repeat(12)],
  Rust: ['rust', read('crates/markit/src/grammar.rs')],
};

/** Column -> steps: `[name, kind, file]`. */
const columns = {
  Markdown: [['module loaded', 'load'], ['one message', 'message'], ['1.4 MB document', 'long'], [`idle ${idle} s`, 'idle']],
  'All four': [...Object.keys(files).map(name => [`+ ${name}`, 'color', name]), [`idle ${idle} s`, 'idle']],
  ...Object.fromEntries(Object.keys(files).map(name => [name, [['first colours', 'color', name], ['edited', 'edit', name]]])),
};

/** Starts a server and resolves once it answers. */
async function serve(root, port) {
  const child = spawn(process.execPath, [join(web, 'tests/serve.mjs'), String(port), root], { stdio: 'ignore' });
  for (let tries = 0; tries < 100; tries++) {
    try { await fetch(`http://127.0.0.1:${port}/`); return { child, base: `http://127.0.0.1:${port}` }; } catch { await sleep(50); }
  }
  child.kill();
  throw new Error(`No server for ${root}`);
}

/** One browser and a page of its own at `url`. */
async function open(url) {
  const profile = mkdtempSync(join(tmpdir(), 'markit-memory-'));
  const child = spawn(process.env.CHROMIUM_PATH ?? 'chromium', ['--headless', '--remote-debugging-port=0', `--user-data-dir=${profile}`, '--no-first-run', 'about:blank'], { stdio: 'ignore' });
  const ended = new Promise(done => { child.once('exit', done); child.once('error', done); });
  const close = async () => { child.kill(); await ended; rmSync(profile, { recursive: true, force: true, maxRetries: 5 }); };
  try {
    let address;
    for (let tries = 0; tries < 400 && !address; tries++) {
      await sleep(50);
      try { address = readFileSync(join(profile, 'DevToolsActivePort'), 'utf8').trim().split('\n'); } catch { /* not listening yet */ }
    }
    if (!address) throw new Error('Chromium did not start; set CHROMIUM_PATH');
    const socket = new WebSocket(`ws://127.0.0.1:${address[0]}${address[1]}`);
    await new Promise((done, failed) => { socket.onopen = done; socket.onerror = failed; });
    const waiting = new Map(); let sent = 0, worker;
    socket.onmessage = ({ data }) => {
      const { id, method, params, result, error } = JSON.parse(data);
      if (method === 'Target.attachedToTarget' && params.targetInfo.type === 'worker') worker = params.sessionId;
      const job = waiting.get(id);
      waiting.delete(id);
      if (error) job?.failed(new Error(error.message)); else job?.done(result);
    };
    const send = (method, params, sessionId) => new Promise((done, failed) => { waiting.set(++sent, { done, failed }); socket.send(JSON.stringify({ id: sent, method, params, sessionId })); });
    const evaluate = async (expression, sessionId) => {
      const { result, exceptionDetails } = await send('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true }, sessionId);
      if (exceptionDetails) throw new Error(exceptionDetails.exception?.description ?? exceptionDetails.text);
      return result.value;
    };
    const { targetId } = await send('Target.createTarget', { url });
    const { sessionId: page } = await send('Target.attachToTarget', { targetId, flatten: true });
    await send('Target.setAutoAttach', { autoAttach: true, waitForDebuggerOnStart: false, flatten: true }, page);
    while (await evaluate('location.href + document.readyState', page) !== `${url}complete`) await sleep(20);
    return { send, evaluate, page, worker: () => worker, close };
  } catch (error) { await close(); throw error; }
}

const ticks = pid => { const fields = readFileSync(`/proc/${pid}/stat`, 'utf8').split(') ')[1].split(' '); return (Number(fields[11]) + Number(fields[12])) * 10; };
function privateBytes(pid) {
  const rollup = readFileSync(`/proc/${pid}/smaps_rollup`, 'utf8');
  return ['Private_Clean', 'Private_Dirty', 'Swap'].reduce((sum, name) => sum + Number(rollup.match(new RegExp(`^${name}:\\s+(\\d+)`, 'm'))?.[1] ?? 0) * 1024, 0);
}

/** Runs in the page. */
const work = async (kind, text, language) => {
  globalThis.markit ??= await import('/index.js');
  globalThis.view ??= new markit.MarkitRenderer(document.createElement('div'));
  const started = performance.now();
  if (kind === 'load') await view.highlight('', '');
  else if (language) await view.highlight(text, language, { grammar: true });
  else await view.render(text);
  const took = performance.now() - started;
  // A long answer's elements are the page's cost, not the engine's.
  if (kind === 'long') { view.destroy(); globalThis.view = undefined; }
  return took;
};

async function run(base, steps) {
  // Any small document of the same origin will do.
  const { send, evaluate, page, worker, close } = await open(`${base}/package.json`);
  try {
    // Chromium runs other pages beside ours. Ours is the process that grows when the page writes to 64 MB.
    const pids = (await send('SystemInfo.getProcessInfo')).processInfo.filter(info => info.type === 'renderer').map(info => info.id);
    const sizes = pids.map(privateBytes);
    await evaluate('globalThis.filled = new Uint8Array(64 * 1048576).fill(1); 0', page);
    const grown = pids.map((id, index) => privateBytes(id) - sizes[index]);
    if (Math.max(...grown) < 50 * MB) throw new Error('The page has no process of its own');
    const pid = pids[grown.indexOf(Math.max(...grown))];
    await evaluate('delete globalThis.filled', page);
    const measure = async () => {
      const sessions = [page, worker()].filter(Boolean);
      let heap = 0;
      for (const session of sessions) {
        await send('HeapProfiler.collectGarbage', {}, session); await send('HeapProfiler.collectGarbage', {}, session);
        heap += (await send('Runtime.getHeapUsage', {}, session)).usedSize;
      }
      await sleep(400);
      const { wasmMemory = 0, grammarMemory = 0 } = worker() ? await evaluate('markitStats()', worker()) : {};
      return { private: privateBytes(pid) / MB, wasm: (wasmMemory + grammarMemory) / MB, heap: heap / MB };
    };
    const rows = [{ step: 'blank page', ...await measure() }];
    for (const [step, kind, name] of steps) {
      if (kind === 'idle') { await sleep(idle * 1000); rows.push({ step, ...await measure() }); continue; }
      let [language, text] = name ? files[name] : [undefined, kind === 'long' ? long() : message];
      // Every line differs, so nothing is answered from what the first pass left.
      if (kind === 'edit') text = text.replaceAll('\n', ' \n');
      const before = ticks(pid);
      const ms = await evaluate(`(${work})(${[kind, text, language].map(value => JSON.stringify(value) ?? 'undefined')})`, page);
      rows.push({ step, ms, cpu: ticks(pid) - before, ...await measure() });
    }
    return rows;
  } finally { await close(); }
}

/** Size and compile time of each module, in this process's V8. */
function compileTimes(root) {
  return ['pkg', 'pkg-grammars'].map(name => {
    const bytes = readFileSync(join(root, name, 'markit_wasm_bg.wasm'));
    const times = Array.from({ length: 9 }, (_, index) => {
      const copy = Buffer.concat([bytes, Buffer.from([0, 2, 1, index])]); // a custom section, or V8 reuses the last one
      const start = performance.now(); new WebAssembly.Module(copy); return performance.now() - start;
    }).sort((a, b) => a - b);
    return `${name} ${(bytes.length / MB).toFixed(2)} MB, compiled in ${times[4].toFixed(1)} ms`;
  }).join('; ');
}

const servers = [];
try {
  for (const [index, root] of roots.entries()) servers.push(await serve(root, 4300 + index));
  const seen = new Map();
  for (let round = 0; round < rounds; round++) for (const [index, { base }] of servers.entries()) {
    // The two columns that end in a pause share it.
    for (const group of [['Markdown', 'All four'], Object.keys(files).slice(0, 2), Object.keys(files).slice(2)]) {
      const results = await Promise.all(group.map(column => run(base, columns[column])));
      results.forEach((rows, at) => rows.forEach((row, line) => {
        const key = JSON.stringify([group[at], line, row.step]);
        if (!seen.has(key)) seen.set(key, roots.map(() => []));
        seen.get(key)[index].push(row);
      }));
    }
  }
  const median = values => { const sorted = values.filter(value => value !== undefined).sort((a, b) => a - b); return sorted.length ? (sorted[(sorted.length - 1) >> 1] + sorted[sorted.length >> 1]) / 2 : undefined; };
  const report = [...seen].map(([key, each]) => {
    const [column, , step] = JSON.parse(key);
    return { column, step, roots: each.map(rows => Object.fromEntries(['private', 'wasm', 'heap', 'cpu', 'ms'].map(name => [name, median(rows.map(row => row[name]))]))) };
  });
  if (process.argv.includes('--json')) console.log(JSON.stringify(report));
  else {
    roots.forEach((root, index) => console.log(`${index + 1}. ${root}: ${compileTimes(root)}`));
    const width = 4 + 8 * roots.length;
    console.log(['column', 'step', 'private', 'wasm', 'heap', 'cpu', 'ms'].map((name, at) => name.padEnd(at < 2 ? 18 : width)).join(''));
    for (const { column, step, roots: each } of report) {
      const cell = (name, digits) => each.map(row => row[name]?.toFixed(digits) ?? '-').join(' > ').padEnd(width);
      console.log(column.padEnd(18) + step.padEnd(18) + cell('private', 1) + cell('wasm', 1) + cell('heap', 1) + cell('cpu', 0) + cell('ms', 0));
    }
  }
} finally { for (const { child } of servers) child.kill(); }
