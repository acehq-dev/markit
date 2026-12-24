// An append to a streaming message costs what the new text costs, not what came before it:
// the hold never rescans the history. Run with `npm run test:node`.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { performance } from 'node:perf_hooks';
import { StreamHold } from '../../stream-hold.js';

const paragraph = n => `Paragraph ${n} has \`code\`, **bold**, a [link](https://example.com/${n}) and\na second line.\n\n`;
function history(bytes) {
  let text = '';
  for (let n = 0; text.length < bytes; n++) text += paragraph(n);
  return text;
}
/** Deltas a provider streams into the open paragraph: words, spans, line and paragraph breaks. */
const deltas = Array.from({ length: 3000 }, (_, i) => [' word', ' `co', 'de`', ' **b', 'old**', '\n', ' more', '\n\nNew'][i % 8]);

let sink = 0;

test('an append reads the new text, not the 2 MB before it', () => {
  const hold = new StreamHold();
  let source = history(2_000_000), appending = 0, reading = 0;
  hold.replace(source);
  for (const delta of deltas) {
    source += delta;
    // One full read is the yardstick, and makes V8 flatten the string outside the append.
    const started = performance.now();
    sink += source.indexOf('\u0000');
    const read = performance.now();
    hold.append(source);
    reading += read - started;
    appending += performance.now() - read;
  }
  assert.equal(sink < 0, true);
  assert.ok(appending < reading / 5, `3,000 appends took ${appending.toFixed(1)} ms; reading the whole text each time took ${reading.toFixed(1)} ms`);
});

test('a replacement still reads the whole source', () => {
  const hold = new StreamHold();
  hold.append('Old text with `code');
  assert.equal(hold.replace('New `text'), 'New '.length);
  assert.equal(hold.append('New `text` and more'), 'New `text` and more'.length);
});
