// node tests/bench/run.mjs [--base url[,url]] [--only name,name] [--seconds 3] [--rounds 1] [--throttle 4] [--profile]
// Streams each shape at a real chat rate and opens a thread of finished answers, then reports
// main-thread, worker and memory costs. For a stream it also reports, per update at p50/p95/p99, the
// main thread's CPU time (`main`), its longest single task (`task`), the worker's job and the wait
// for the drawn update. Serve each runtime under test at its own --base; two of
// them alternate within every round, and the report is the median of each over the rounds.
import { chromium } from '@playwright/test';

const arg = (name, fallback) => { const at = process.argv.indexOf(`--${name}`); return at === -1 ? fallback : process.argv[at + 1]; };
const bases = arg('base', 'http://127.0.0.1:4173').split(',');
const rounds = Number(arg('rounds', 1));
const only = arg('only')?.split(',');
const seconds = Number(arg('seconds', 3));
const throttle = Number(arg('throttle', 1));
const profile = process.argv.includes('--profile');
const browser = await chromium.launch({ ...(process.env.CHROMIUM_PATH ? { executablePath: process.env.CHROMIUM_PATH } : { channel: 'chromium' }), args: ['--js-flags=--expose-gc'] });

const quantiles = (name, values) => {
  const sorted = values.toSorted((a, b) => a - b);
  return Object.fromEntries([50, 95, 99].map(p => [`${name}P${p}`, +sorted[Math.min(sorted.length - 1, Math.floor(sorted.length * p / 100))].toFixed(2)]));
};
/** CPU milliseconds the page's main thread spent between one update's mark and the next. */
function updateCosts(events) {
  const marks = events.filter(event => event.name === 'markit-update').sort((a, b) => a.ts - b.ts);
  const { pid, tid } = marks[0];
  const main = marks.map(() => 0), task = marks.map(() => 0);
  let at = 0;
  for (const event of events.filter(event => event.ph === 'X' && /RunTask$/.test(event.name) && event.pid === pid && event.tid === tid).sort((a, b) => a.ts - b.ts)) {
    const end = event.ts + event.dur;
    while (at + 1 < marks.length && marks[at + 1].ts <= event.ts) at++;
    if (end < marks[0].ts) continue;
    const ms = (event.tdur ?? event.dur) / 1000;
    main[at] += ms; task[at] = Math.max(task[at], ms);
  }
  return { main, task };
}

async function measure(base, name, work) {
  const context = await browser.newContext({ viewport: { width: 1200, height: 900 } });
  const page = await context.newPage();
  await page.goto(`${base}/tests/bench/stream.html`);
  // As a chat host sets it up: folded fences, and no per-block content-visibility, which
  // would give a virtualized transcript placeholder heights.
  await page.addStyleTag({ content: '.markit .mk-block { content-visibility: visible; contain-intrinsic-size: none; }' });
  const cdp = await context.newCDPSession(page);
  if (throttle > 1) await cdp.send('Emulation.setCPUThrottlingRate', { rate: throttle });
  await cdp.send('Performance.enable');
  await cdp.send('HeapProfiler.enable');
  const metrics = async () => Object.fromEntries((await cdp.send('Performance.getMetrics')).metrics.map(m => [m.name, m.value]));
  await page.evaluate(async () => {
    globalThis.markit = await import('/index.js');
    globalThis.shapes = await import('/tests/bench/shapes.js');
    const warm = new markit.MarkitRenderer(document.createElement('div'));
    await warm.render('warm `up`\n\n```ts\nlet a = 1;\n```\n');
    warm.destroy();
  });
  const worker = page.workers()[0];
  await worker.evaluate(() => {
    globalThis.busy = 0; globalThis.jobs = 0; globalThis.each = [];
    const inner = self.onmessage;
    self.onmessage = async event => { const at = performance.now(); try { await inner(event); } finally { const took = performance.now() - at; busy += took; jobs++; each.push(took); } };
  });
  await cdp.send('HeapProfiler.collectGarbage');
  if (profile) { await cdp.send('Profiler.enable'); await cdp.send('Profiler.setSamplingInterval', { interval: 100 }); await cdp.send('Profiler.start'); }
  const traced = work.run === stream && !profile;
  if (traced) await browser.startTracing(page, { categories: ['toplevel', 'devtools.timeline', 'blink.user_timing', '__metadata'] });
  const before = await metrics();
  const { lags, ...result } = await page.evaluate(work.run, work.arg);
  const after = await metrics();
  const perUpdate = traced ? updateCosts(JSON.parse(await browser.stopTracing()).traceEvents) : null;
  if (profile) {
    const taken = (await cdp.send('Profiler.stop')).profile, nodes = new Map(taken.nodes.map(node => [node.id, node])), self = new Map();
    taken.samples.forEach((id, index) => {
      const { functionName, url, lineNumber } = nodes.get(id).callFrame, key = `${functionName || '(anonymous)'} ${url.split('/').pop()}:${lineNumber + 1}`;
      self.set(key, (self.get(key) ?? 0) + taken.timeDeltas[index] / 1000);
    });
    console.error(`${name}\n${[...self].filter(([key]) => !/^\((idle|program)\)/.test(key)).sort((a, b) => b[1] - a[1]).slice(0, 14).map(([key, ms]) => `  ${ms.toFixed(1)} ms  ${key}`).join('\n')}`);
  }
  const own = await worker.evaluate(() => { gc?.(); return { busy, jobs, each, ...markitStats() }; });
  await cdp.send('HeapProfiler.collectGarbage');
  await cdp.send('HeapProfiler.collectGarbage');
  const rest = await metrics();
  const ms = key => +((after[key] - before[key]) * 1000).toFixed(1);
  const row = {
    ...result,
    taskMs: ms('TaskDuration'), scriptMs: ms('ScriptDuration'), styleMs: ms('RecalcStyleDuration'), layoutMs: ms('LayoutDuration'),
    workerMs: +own.busy.toFixed(1), jobs: own.jobs, streams: own.streams, wasmMB: +(own.wasmMemory / 1048576).toFixed(1),
    ...(perUpdate && { ...quantiles('main', perUpdate.main), ...quantiles('task', perUpdate.task), ...quantiles('worker', own.each), ...quantiles('wait', lags) }),
    heapMB: +((rest.JSHeapUsedSize - before.JSHeapUsedSize) / 1048576).toFixed(2), nodes: rest.Nodes - before.Nodes,
  };
  await context.close();
  return row;
}

const stream = async ({ shape, seconds }) => {
  const text = shapes.shapes[shape]();
  const root = document.querySelector('#answer');
  const renderer = new markit.MarkitRenderer(root, { flavor: 'agent', code: { lineNumbersFrom: 10, collapseAfter: 20 } });
  const lags = [];
  const steps = Math.round(seconds * 40);
  const size = Math.ceil(text.length / steps);
  for (let at = size; at < text.length; at += size) {
    const next = new Promise(resolve => setTimeout(resolve, 25));
    performance.mark('markit-update');
    const started = performance.now();
    await renderer.render(text.slice(0, at), { finalized: false });
    lags.push(performance.now() - started);
    await next;
  }
  await renderer.render(text);
  await new Promise(resolve => requestAnimationFrame(() => setTimeout(resolve, 50)));
  globalThis.kept = renderer;
  return { chars: text.length, updates: lags.length, lags };
};
const mount = async ({ answers }) => {
  const texts = Array.from({ length: answers }, (_, n) => shapes.shapes.mixed().slice(0, 6_000 + (n % 7) * 1_000).replace(/queue/g, `queue${n}`));
  const root = document.querySelector('#answer');
  const started = performance.now();
  globalThis.kept = texts.map(text => {
    const element = document.createElement('div');
    root.append(element);
    const renderer = new markit.MarkitRenderer(element, { flavor: 'agent' });
    return renderer;
  });
  await Promise.all(kept.map((renderer, index) => renderer.render(texts[index]).then(() => {})));
  const drawnMs = performance.now() - started;
  await new Promise(resolve => requestAnimationFrame(() => setTimeout(resolve, 100)));
  return { answers, drawnMs: +drawnMs.toFixed(1) };
};
/** A long session: answers arrive one after another and all stay on the page. */
const session = async ({ answers }) => {
  const root = document.querySelector('#answer'), base = shapes.shapes.mixed().slice(0, 8_000);
  globalThis.kept = [];
  for (let n = 0; n < answers; n++) {
    const element = document.createElement('div');
    root.append(element);
    kept.push(new markit.MarkitRenderer(element, { flavor: 'agent' }));
    await kept[n].render(base.replaceAll('queue', `queue${n}`));
  }
  return { answers };
};

const works = {
  ...Object.fromEntries(['mixed', 'fence300', 'fence1200', 'diff300', 'list250', 'table250'].map(shape => [shape, { run: stream, arg: { shape, seconds } }])),
  mount60: { run: mount, arg: { answers: 60 } },
  session200: { run: session, arg: { answers: 200 } },
};
const median = values => values.toSorted((a, b) => a - b)[Math.floor(values.length / 2)];
for (const [name, work] of Object.entries(works)) {
  if (only && !only.includes(name)) continue;
  const rows = bases.map(() => []);
  for (let round = 0; round < rounds; round++) for (const [index, base] of bases.entries()) rows[index].push(await measure(base, name, work));
  for (const [index, base] of bases.entries()) {
    const middle = Object.fromEntries(Object.keys(rows[index][0]).map(key => [key, median(rows[index].map(row => row[key]))]));
    console.log(JSON.stringify({ name, base: base.split(':').at(-1), ...middle }));
  }
}
await browser.close();
