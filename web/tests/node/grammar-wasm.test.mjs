// The Wasm build colours with its own regex matcher. Native builds use Oniguruma,
// and `grammar.json` holds what they give.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import * as grammars from '../../pkg-grammars/markit_wasm.js';

const exports = grammars.initSync({ module: await readFile(new URL('../../pkg-grammars/markit_wasm_bg.wasm', import.meta.url)) });
const fixtures = JSON.parse(await readFile(new URL('../../../crates/markit/tests/fixtures/grammar.json', import.meta.url), 'utf8'));

test('Wasm grammar colours are the native ones', () => {
  for (const { language, source, json } of fixtures) assert.equal(grammars.highlightGrammar(source, language), json, language);
});

test('colouring several large grammars keeps the module small', () => {
  const samples = {
    ts: 'export async function load<T>(path: string): Promise<T | undefined> {\n  return cache.get(path) as T;\n}\n',
    tsx: 'const View = ({ title }: Props) => <h1 className="title">{title}</h1>;\n',
    python: 'async def load(path: str) -> dict:\n    return json.loads(f"{path}")\n',
    rust: 'impl<T: Clone> Cache<T> { fn get(&self, key: &str) -> Option<T> { None } }\n',
    css: '.title > a:hover { color: rgb(0 0 0 / 50%); }\n',
    html: '<p class="x">text <script>let a = 1;</script></p>\n',
  };
  for (const [language, source] of Object.entries(samples)) assert.equal(JSON.parse(grammars.highlightGrammar(source, language)).plain, false, language);
  // Byte automata for these took more than 150 MB.
  assert.ok(exports.memory.buffer.byteLength < 16 * 1024 * 1024, `${exports.memory.buffer.byteLength} bytes`);
});
