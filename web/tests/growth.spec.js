import { test, expect } from '@playwright/test';

test.beforeEach(async ({ page }) => {
  await page.goto('/'); await expect(page.locator('#status')).toContainText('Ready');
  await page.evaluate(async () => {
    const { MarkitRenderer } = await import('/index.js');
    window.make = options => { const element = document.createElement('div'); document.body.append(element); return [element, new MarkitRenderer(element, options)]; };
    window.code = (count, from = 0) => Array.from({ length: count }, (_, i) => `const value${from + i} = "${i}"; // step ${i}`).join('\n');
  });
});

test('a fence streaming past the virtual size keeps its viewport, scroll position and visible rows', async ({ page }) => {
  const result = await page.evaluate(async () => {
    const [element, live] = make();
    const text = lines => '```ts\n' + code(lines);
    await live.render(text(390), { finalized: false });
    const pre = element.querySelector('pre');
    await live.render(text(500), { finalized: false });
    const crossed = element.querySelector('pre') === pre;
    pre.scrollTop = 60 * 22;
    await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
    const row = [...pre.querySelectorAll('.mk-line')].find(line => line.dataset.line === '65');
    for (const lines of [501, 640, 900]) await live.render(text(lines), { finalized: false });
    const kept = { same: element.querySelector('pre') === pre, scroll: pre.scrollTop, row: row.isConnected };
    pre.scrollTop = pre.scrollHeight;
    await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
    const mounted = [...pre.querySelectorAll('.mk-line')].map(line => Number(line.dataset.line));
    return { crossed, kept, last: mounted.at(-1), run: mounted.every((line, i) => !i || line === mounted[i - 1] + 1), count: mounted.length, height: pre.scrollHeight };
  });
  expect(result.crossed).toBe(true);
  expect(result.kept).toEqual({ same: true, scroll: 60 * 22, row: true });
  expect(result.last).toBe(900);
  expect(result.run).toBe(true);
  expect(result.count).toBeLessThan(80);
  expect(result.height).toBe(900 * 22 + 20);
});

test('rows skipped behind a fold take exactly the room they need, keep their text and show once unfolded', async ({ page }) => {
  const result = await page.evaluate(async () => {
    const sources = {
      ts: code(180) + '\nconst longest = "' + 'x'.repeat(300) + '";\n' + code(100, 200),
      go: code(120) + '\n' + '\t'.repeat(9) + 'return "' + 'y'.repeat(200) + '"\n' + code(90),
      diff: '@@ -1,200 +1,200 @@\n' + Array.from({ length: 200 }, (_, i) => `${'-+ '[i % 3]}const v${i} = ${i};${i === 170 ? 'z'.repeat(240) : ''}`).join('\n'),
    };
    const sizes = [];
    for (const [language, source] of Object.entries(sources)) for (const lineNumbersFrom of [1, 10_000]) {
      const [element, once] = make({ code: { lineNumbersFrom, collapseAfter: 20 } });
      await once.render('```' + language + '\n' + source + '\n```\n');
      const pre = element.querySelector('pre'), chunks = element.querySelectorAll('.mk-rows');
      const skipped = [...chunks].filter(chunk => !chunk.firstElementChild.checkVisibility({ contentVisibilityAuto: true })).length;
      const size = () => pre.firstElementChild.getBoundingClientRect(), lazy = size();
      const range = document.createRange(); range.selectNodeContents(pre);
      const text = range.toString() === source + '\n';
      element.querySelector('[data-markit-toggle]').click();
      await new Promise(resolve => requestAnimationFrame(() => setTimeout(resolve)));
      const hidden = [...chunks].filter(chunk => !chunk.firstElementChild.checkVisibility({ contentVisibilityAuto: true })).length;
      sizes.push({ language, lineNumbersFrom, skipped, hidden, text, height: size().height - lazy.height, width: size().width - lazy.width });
      element.remove(); once.destroy();
    }
    return sizes;
  });
  for (const size of result) {
    expect(size.skipped, JSON.stringify(size)).toBeGreaterThan(0);
    expect(size.hidden).toBe(0);
    expect(size.text).toBe(true);
    expect(size.height, JSON.stringify(size)).toBe(0);
    // Tab stops count from the row's start, gutter included, so a tabbed line may be a stop narrower.
    expect(Math.abs(size.width), JSON.stringify(size)).toBeLessThanOrEqual(size.language === 'go' ? 32 : 2);
  }
});

const items = n => Array.from({ length: n }, (_, i) => [
  `- **Item ${i}** with \`code ${i}\` and [a link](https://example.com/${i})`,
  i % 7 === 3 ? `  - nested ${i}\n    1. deeper` : '',
  i % 9 === 4 ? `- [${i % 2 ? 'x' : ' '}] a task` : '',
  i % 11 === 5 ? `- with code\n\n  \`\`\`ts\n  const a${i} = ${i};\n  \`\`\`` : '',
].filter(Boolean).join('\n')).join('\n');
const rows = (n, cell = i => `cell ${i}`) => `| a | b |\n| - | -: |\n${Array.from({ length: n }, (_, i) => `| ${cell(i)} | \`${i}\` |`).join('\n')}\n`;
const growing = {
  'a list with nested items, tasks and code': `Intro\n\n${items(60)}\n\nAfter the list.\n`,
  'an ordered list that turns loose': `3. first\n${Array.from({ length: 60 }, (_, i) => `${i + 4}. item ${i} ${'word '.repeat(6)}`).join('\n')}\n\n70. late and loose\n\nEnd.\n`,
  'a table': `${rows(80)}\nAfter.\n`,
  'a table whose cells hold stray row tags': `${rows(60, i => (i % 13 === 7 ? '<tr> <td>' : `<kbd>${i}</kbd>`))}\nAfter.\n`,
  'a list in raw HTML': `<details>\n<summary>More</summary>\n\n${items(40)}\n\n</details>\n\nAfter.\n`,
  'a list whose links resolve late': `${Array.from({ length: 60 }, (_, i) => `- see [note ${i}][n] ${'word '.repeat(5)}`).join('\n')}\n\n[n]: https://example.com/n\n`,
};
for (const [name, source] of Object.entries(growing)) {
  test(`${name} streams to what a fresh render draws`, async ({ page }) => {
    const pairs = await page.evaluate(async source => Promise.all(['default', 'agent'].flatMap(flavor => [13, 29].map(async seed => {
      const [element, live] = make({ flavor }), [other, once] = make({ flavor });
      // Uneven pieces, so updates end inside items, tags and markers alike.
      for (let at = seed, step = seed; at < source.length; at += step, step = 9 + (step * 7) % 83) await live.render(source.slice(0, at), { finalized: false });
      await live.render(source); await once.render(source);
      return { flavor, seed, streamed: element.innerHTML, fresh: other.innerHTML };
    }))), source);
    for (const { streamed, fresh } of pairs) expect(streamed).toBe(fresh);
  });
}

test('new list items and table rows leave the finished ones alone, host changes included', async ({ page }) => {
  const touched = await page.evaluate(async ({ list, table }) => {
    const counts = [];
    for (const [text, selector] of [[list, 'li'], [table, 'tbody tr']]) {
      const [element, live] = make({ flavor: 'agent' });
      let at = Math.floor(text.length / 2);
      await live.render(text.slice(0, at), { finalized: false });
      await live.render(text.slice(0, at += 10), { finalized: false });
      const done = element.querySelectorAll(selector)[5];
      done.setAttribute('data-host', 'mine');
      const early = new Set([...element.querySelectorAll(selector)].slice(0, 20));
      let records = 0;
      const observer = new MutationObserver(list => { for (const { target } of list) if (early.has((target.nodeType === 1 ? target : target.parentElement).closest(selector))) records++; });
      observer.observe(element, { childList: true, subtree: true, characterData: true, attributes: true });
      for (; at < text.length - 40; at += 23) await live.render(text.slice(0, at), { finalized: false });
      await new Promise(resolve => setTimeout(resolve));
      counts.push({ records, host: done.isConnected && done.getAttribute('data-host') });
    }
    return counts;
  }, { list: items(80), table: rows(120) });
  expect(touched).toEqual([{ records: 0, host: 'mine' }, { records: 0, host: 'mine' }]);
});

test('finished messages leave no parser state behind, and still fold, copy and change', async ({ page, context }) => {
  await context.grantPermissions(['clipboard-read', 'clipboard-write']);
  const text = '# Title\n\n- one\n- two\n\n```ts\nlet a = 1;\nlet b = 2;\nlet c = 3;\nlet d = 4;\nlet e = 5;\n```\n\nLast words.\n';
  await page.evaluate(async text => {
    window.many = Array.from({ length: 12 }, () => make({ code: { collapseAfter: 1 } }));
    for (const [, renderer] of many) await renderer.render(text);
  }, text);
  await expect.poll(() => page.workers()[0].evaluate(() => self.markitStats().streams)).toBeLessThanOrEqual(4);
  const first = page.locator('div.markit').first();
  await expect(first.locator('pre')).toHaveCount(1);
  await first.getByRole('button', { name: 'Show all 5 lines' }).click();
  await expect(first.getByRole('button', { name: 'Collapse' })).toBeVisible();
  await first.getByRole('button', { name: 'Copy code' }).click();
  await expect.poll(() => page.evaluate(() => navigator.clipboard.readText())).toContain('let e = 5;');
  const same = await page.evaluate(async text => {
    const [element, renderer] = many[0], [other, once] = make({ code: { collapseAfter: 1 } });
    const title = element.querySelector('h1');
    await renderer.render(text + '\nMore.\n'); await once.render(text + '\nMore.\n');
    return { title: title.isConnected, text: element.textContent.replace('Copied to clipboard', '').replace('Copied', 'Copy') === other.textContent };
  }, text);
  expect(same).toEqual({ title: true, text: true });
});

test('a render reports the first block it may have changed', async ({ page }) => {
  const from = await page.evaluate(async () => {
    const [, live] = make();
    const seen = [];
    for (const text of ['One.\n\nTwo', 'One.\n\nTwo more.\n\nThree', 'One.\n\nTwo more.\n\nThree is longer.\n\nFour'])
      seen.push((await live.render(text, { finalized: false })).changed_from);
    seen.push((await live.render('Zero.\n\nTwo more.')).changed_from);
    return seen;
  });
  expect(from).toEqual([0, 1, 2, 0]);
});

test('a long list, table or noted answer streams to exactly what one render shows', async ({ page }) => {
  const result = await page.evaluate(async () => {
    const item = i => `- Item **${i}** 🦀 with \`code\` and [a link](https://example.com/${i})${i % 9 ? '' : '\n\n  ```ts\n  const n = ' + i + ';\n  ```\n'}`;
    const rows = Array.from({ length: 60 }, (_, i) => `| row ${i} é | \`${i}\` | $x_${i}$ |`).join('\n');
    const sources = {
      list: Array.from({ length: 60 }, (_, i) => item(i)).join('\n') + '\n\nAfter the list.\n',
      table: `| a | b | c |\n|---|:-:|--:|\n${rows}\n\nAfter the table.\n`,
      notes: `The claim.[^1]\n\n[^1]: The source.\n\n${'A paragraph that settles.\n\n'.repeat(40)}Again[^1].\n`,
    };
    const differences = {};
    for (const [name, source] of Object.entries(sources)) {
      const [streamed, live] = make({ flavor: 'agent' }), [whole, once] = make({ flavor: 'agent' });
      for (let end = 37; end < source.length; end += 37) if (source.slice(end - 1, end + 1) !== '🦀') await live.render(source.slice(0, end), { finalized: false });
      await live.render(source); await once.render(source);
      differences[name] = streamed.innerHTML === whole.innerHTML && streamed.textContent.includes(name === 'notes' ? 'The source.' : 'After');
      live.destroy(); once.destroy(); streamed.remove(); whole.remove();
    }
    return differences;
  });
  expect(result).toEqual({ list: true, table: true, notes: true });
});
