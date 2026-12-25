import { test, expect } from '@playwright/test';

test.beforeEach(async ({ page }) => { await page.goto('/'); await expect(page.locator('#status')).toContainText('Ready'); });

test('renderers share one worker and keep separate streams', async ({ page }) => {
  const texts = await page.evaluate(async () => {
    const { MarkitRenderer } = await import('/index.js');
    const views = Array.from({ length: 24 }, () => {
      const element = document.createElement('div'); document.body.append(element);
      return new MarkitRenderer(element);
    });
    // Interleave growing sources so each stream sends appends to the same worker.
    for (let step = 0; step < 6; step++) {
      await Promise.all(views.map((view, i) => view.render(`# Message ${i}\n\n` + 'word '.repeat(step * 3) + `step ${step}`, { finalized: false })));
    }
    await Promise.all(views.map((view, i) => view.render(`# Message ${i}\n\n` + 'word '.repeat(15) + 'step 5\n\n```ts\nconst x = 1;\n```\n')));
    window.views = views;
    return [...document.querySelectorAll('body > div.markit')].map(el => el.textContent);
  });
  expect(texts).toHaveLength(24);
  texts.forEach((text, i) => { expect(text).toContain(`Message ${i}`); expect(text).toContain('step 5'); expect(text).toContain('const x = 1;'); });
  expect(page.workers()).toHaveLength(1);
});

test('edits that are not appends resend the source', async ({ page }) => {
  const html = await page.evaluate(async () => {
    const { MarkitRenderer } = await import('/index.js');
    const element = document.createElement('div'); document.body.append(element);
    const view = new MarkitRenderer(element);
    await view.render('Hello **wor', { finalized: false });
    await view.render('Hello **world**', { finalized: false });
    await view.render('Goodbye *moon*');
    return element.innerHTML;
  });
  expect(html).toContain('<em>moon</em>');
  expect(html).not.toContain('Hello');
});

test('destroying one renderer cancels only its work and frees its stream', async ({ page }) => {
  const result = await page.evaluate(async () => {
    const { MarkitRenderer } = await import('/index.js');
    const make = () => { const element = document.createElement('div'); document.body.append(element); return [element, new MarkitRenderer(element)]; };
    const [, doomed] = make(); const [kept, survivor] = make();
    const big = '```rust\n' + 'let value = 1;\n'.repeat(20000) + '```\n';
    const pending = doomed.render(big).then(() => 'resolved', error => error.message);
    const other = survivor.render('Still **here**');
    doomed.destroy(); doomed.destroy();
    const late = await doomed.render('x').then(() => 'resolved', error => error.message);
    await other;
    return { pending: await pending, late, kept: kept.innerHTML };
  });
  expect(result.pending).toBe('Renderer disposed');
  expect(result.late).toBe('Renderer disposed');
  expect(result.kept).toContain('<strong>here</strong>');
  expect(page.workers()).toHaveLength(1);
});

test('dedicated workers opt out and terminate on destroy; shared workers restart', async ({ page }) => {
  const closed = new Promise(resolve => page.on('worker', worker => worker.on('close', resolve)));
  await page.evaluate(async () => {
    const { MarkitRenderer } = await import('/index.js');
    const element = document.createElement('div'); document.body.append(element);
    window.dedicated = new MarkitRenderer(element, { worker: 'dedicated' });
    await window.dedicated.render('Own *worker*');
  });
  expect(page.workers()).toHaveLength(2);
  await page.evaluate(() => window.dedicated.destroy());
  await closed;
  await expect.poll(() => page.workers().length).toBe(1);
  const html = await page.evaluate(async () => {
    const { terminateMarkitWorkers } = await import('/index.js');
    await window.renderer.render('Before restart', { finalized: false });
    terminateMarkitWorkers();
    await window.renderer.render('Before restart, after **restart**');
    return document.querySelector('#preview').innerHTML;
  });
  expect(html).toContain('<strong>restart</strong>');
  expect(html.match(/Before restart/g)).toHaveLength(1);
});

test('streamed code fences grow in place and match a fresh render', async ({ page }) => {
  const result = await page.evaluate(async () => {
    const { MarkitRenderer } = await import('/index.js');
    const make = () => { const element = document.createElement('div'); document.body.append(element); return [element, new MarkitRenderer(element)]; };
    const source = 'Intro\n\n```ts title="a.ts"\n' + Array.from({ length: 40 }, (_, i) => i === 20 ? '/* opens a comment' : i === 25 ? 'closes it */ const s = "😀";' : `const v${i} = ${i}; // line`).join('\n') +
      '\n```\n\n```diff\n--- a\n+++ b\n@@ -1,20 +1,20 @@\n' + '-old line\n+new "line" 😀\n context\n'.repeat(12) + '```\n\nAfter.\n';
    const [streamed, live] = make();
    let kept = 0, fence;
    for (let at = 3; at < source.length; at += 3) {
      // Every other update is answered before the one ahead of it is drawn.
      if (at % 2) live.render(source.slice(0, at - 1), { finalized: false });
      await live.render(source.slice(0, at), { finalized: false });
      const current = streamed.querySelector('.mk-codeblock code');
      if (current && fence === current) kept++;
      fence = current;
    }
    await live.render(source);
    const [fresh, once] = make();
    await once.render(source);
    return { same: streamed.innerHTML === fresh.innerHTML, kept };
  });
  expect(result.same).toBe(true);
  expect(result.kept).toBeGreaterThan(100);
});

test('preloading starts the shared worker that the first renderer reuses', async ({ page }) => {
  const spawned = [];
  page.on('worker', worker => spawned.push(worker));
  await page.evaluate(async () => {
    const { preloadMarkit, terminateMarkitWorkers } = await import('/index.js');
    terminateMarkitWorkers();
    preloadMarkit(); preloadMarkit();
  });
  await expect.poll(() => spawned.length).toBe(1);
  await page.evaluate(async () => {
    const { MarkitRenderer } = await import('/index.js');
    const views = [1, 2, 3].map(() => new MarkitRenderer(document.body.appendChild(document.createElement('div'))));
    await Promise.all(views.map((view, i) => view.render(`# Preloaded ${i}\n`)));
  });
  await expect(page.locator('body > div.markit h1')).toHaveText(['Preloaded 0', 'Preloaded 1', 'Preloaded 2']);
  expect(spawned).toHaveLength(1);
});

/** Renders 1.4 MB and frees its stream, which leaves the worker's memory at its peak. */
const renderLongDocument = async () => {
  const { MarkitRenderer } = await import('/index.js');
  const view = new MarkitRenderer(document.createElement('div'));
  const part = '## Part\n\nA **paragraph** with `code` and [a link](https://example.com).\n\n- one\n- two\n\n```ts\nconst a = 1;\n```\n\n';
  await view.render(part.repeat(Math.ceil(1.4e6 / part.length)));
  view.destroy();
};
const heldBy = worker => worker.evaluate(() => { const { wasmMemory, grammarMemory } = self.markitStats(); return wasmMemory + grammarMemory; });

test('a quiet worker gives back the memory of a long document, and renderers go on', async ({ page }) => {
  await page.evaluate(() => window.renderer.render('Before', { finalized: true }));
  const first = page.workers()[0];
  await page.evaluate(renderLongDocument);
  expect(await heldBy(first)).toBeGreaterThan(16 * 1024 * 1024);
  await expect.poll(() => page.workers().length === 1 && page.workers()[0] !== first, { timeout: 15000 }).toBe(true);
  // The next message goes to the new worker, which has not seen the start of it.
  await page.evaluate(() => window.renderer.render('Before and **after**'));
  await expect(page.locator('#preview strong')).toHaveText('after');
  expect(await heldBy(page.workers()[0])).toBeLessThan(8 * 1024 * 1024);
});

test('a worker with an open line highlighter or a growing message is not replaced', async ({ page }) => {
  await page.evaluate(async () => {
    const { LineHighlighter } = await import('/index.js');
    window.lines = new LineHighlighter('rust');
    await window.lines.setText('fn a() {}\n');
  });
  const first = page.workers()[0];
  await page.evaluate(renderLongDocument);
  await page.waitForTimeout(4000);
  expect(page.workers()).toEqual([first]);
  expect(await page.evaluate(() => window.lines.tokens(0, 1))).toHaveLength(1);
  await page.evaluate(async () => { await window.renderer.render('Still', { finalized: false }); await window.lines.free(); });
  await page.waitForTimeout(4000);
  expect(page.workers()).toEqual([first]);
  await page.evaluate(() => window.renderer.render('Still here'));
  await expect.poll(() => page.workers().length === 1 && page.workers()[0] !== first, { timeout: 15000 }).toBe(true);
});
