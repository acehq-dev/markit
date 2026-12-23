import { test, expect } from '@playwright/test';

for (const colorScheme of ['light', 'dark']) test(`packed visible rows paint like Rust HTML for Unicode, multiline tokens, diffs and every colour (${colorScheme})`, async ({ page }) => {
  await page.emulateMedia({ colorScheme });
  await page.goto('/'); await expect(page.locator('#status')).toContainText('Ready');
  const failures = await page.evaluate(async () => {
    const wasm = await import('/pkg/markit_wasm.js'); await wasm.default();
    const { codeLines } = await import('/code-lines.js');
    const { paintedRows } = await import('/tests/painted.js');
    const fixtures = [
      ['const café = "😀";\n/* multi\nline */\nfn()', 'ts'],
      ['-old\n+new\n@@ header\n context', 'diff'],
      ['', 'rust'], ['\n\n', 'unknown'],
      ['<x a="&">\r\ntext\n', 'html'],
      ['// note\nclass Shelf extends Base { size = 0xff; run(a: Map) { return this.go("s", null); } }\n', 'ts'],
      // 8,000 runs: the largest fence that renderHtml still colours (its budget is 8,192).
      ['let x = 1;\n'.repeat(2000), 'rust'],
    ];
    const failures = [];
    for (const [source, language] of fixtures) {
      const markdown = '```' + language + '\n' + source + '\n```';
      const baseline = document.createElement('div'); baseline.className = 'markit'; document.body.append(baseline); baseline.innerHTML = wasm.renderHtml(markdown);
      const fullSource = baseline.querySelector('code').textContent;
      const lines = codeLines(fullSource, wasm.highlightCodePacked(fullSource, language), language === 'diff' ? wasm.diffRows(fullSource) : null);
      const expected = paintedRows(baseline);
      baseline.querySelector('code').replaceChildren(...lines.slice(0, lines.length));
      const actual = paintedRows(baseline);
      const line = expected.findIndex((row, index) => JSON.stringify(row) !== JSON.stringify(actual[index]));
      if (line !== -1 || actual.length !== expected.length) failures.push({ language, line, expected: expected[line], actual: actual[line] });
      baseline.remove();
    }
    return failures;
  });
  expect(failures).toEqual([]);
});

test('initial DOM never constructs offscreen code rows and scrolling reconstructs exact last line', async ({ page }) => {
  await page.goto('/'); await expect(page.locator('#status')).toContainText('Ready');
  const count = await page.evaluate(async () => {
    let built = 0;
    const create = document.createElement.bind(document);
    document.createElement = (...args) => { const element = create(...args); if (args[0] === 'span') built++; return element; };
    try { await window.renderer.render('```rust\n' + 'let café = "😀";\n'.repeat(5000) + 'last();\n```'); }
    finally { document.createElement = create; }
    return built;
  });
  expect(count).toBeLessThan(400);
  await page.locator('pre').evaluate(pre => { pre.scrollTop = pre.scrollHeight; });
  await expect(page.locator('pre')).toContainText('last();');
});

test('nested code payloads paint exactly like the existing Rust HTML API', async ({ page }) => {
  await page.goto('/'); await expect(page.locator('#status')).toContainText('Ready');
  const [actual, wanted] = await page.evaluate(async () => {
    const { paintedRows } = await import('/tests/painted.js');
    const wasm = await import('/pkg/markit_wasm.js'); await wasm.default();
    const markdown = '> quote\n>\n> ```ts title="nested.ts"\n> const café = "😀";\n> /* multi\n> line */\n> ```\n\n- item\n\n  ```diff\n  -old\n  +new\n  ```';
    const expected = document.createElement('div'); expected.className = 'markit'; document.body.append(expected); expected.innerHTML = wasm.renderHtml(markdown);
    await window.renderer.render(markdown);
    const headers = root => [...root.querySelectorAll('.mk-codeblock > header')].map(header => header.outerHTML);
    const preview = document.querySelector('#preview');
    return [preview, expected].map(root => ({ headers: headers(root), rows: paintedRows(root) }));
  });
  expect(actual.rows.length).toBeGreaterThan(5);
  expect(actual).toEqual(wanted);
});
