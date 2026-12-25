# Changelog

## 0.5.1

- Web: coloured code keeps far less memory. A page that has coloured TypeScript, TSX, Python and Rust holds 29 MB of it instead of 218. Grammar rules now run in a small matcher of markit's own (`crates/fancy-regex`), which shares its tables between rules and bounds what it keeps.
- Web: the first block in a language is coloured several times sooner. In one app TypeScript went from 475 to 62 ms, TSX from 345 to 30, Rust from 55 to 13 and Python from 60 to 13. The colours are the same.
- Web: the grammar module no longer carries a second copy of the Markdown renderer and its maths font.
- Web: a worker that a long document made large is replaced once it has been quiet for three seconds, because WebAssembly memory never shrinks. See [Web](docs/integration.md).
- iOS, Android and React Native are unchanged.

## Unreleased

- Web: grammar highlighting holds a fraction of the memory. Colouring a TypeScript file kept about 90 MB of Wasm memory and now keeps 7; TypeScript, TSX, Python and Rust together went from 193 to 9 MB. The first file of a language takes about a fifth of the processor time. Colours are the same, except as the next item says. The matcher behind it, `crates/fancy-regex`, is partly derived from the published fancy-regex 0.16.2 (MIT) and takes its Unicode tables from the regex-syntax crate.
- Web: a JavaScript `import` followed by 19 or more spaces is coloured like any other. The pattern matcher used to give up on such a line, which left `from` plain.
- Web: `pkg-grammars` has only `highlightGrammar` and `LineHighlighter`, which makes it 1.8 MB instead of 4.6. Everything else is in `pkg`, where the package's own code always took it from. Code that imported rendering from `pkg-grammars/markit_wasm.js` imports it from `pkg/markit_wasm.js`.
- Web: a worker that has grown past 16 MB of Wasm memory, as after a very long document, is replaced by a fresh one after three quiet seconds. Renderers go on as before. A worker with an open `LineHighlighter` or a message that is still being written is kept.
- Web: the Wasm files no longer carry function names.

## 0.5.0

- New `@markit/react-native`: one Markdown component with the same props on iPhone and Android, drawn by native text. New text goes straight from JavaScript to a background thread, with `follow` without a React render. See [React Native](docs/integration.md#react-native).
- Android: `MarkitInlineView` sizes itself to its text, so an answer can be a row of a list. `MarkitAnswer` parses, styles and lays text out on a background thread, and the main thread only shows finished lines. Holding code selects across the whole block.
- iOS: `MarkitAnswerView` does the same with a `MarkitAnswer`. `MarkitInlineView` and `MarkitView` are unchanged.
- iOS and Android: formulas stand on the baseline of the text around them. They sat too low, more so the taller the formula.
- iOS: emphasis slants a font that has no italic face. It used to stay upright.
- iOS: a code block has no extra space under its last line.
- Code keeps its colours up to 65,536 coloured runs in one block, up from 8,192 (about 1,200 lines).
- iOS: `MarkitTheme` gains `codeLineSpacing`, `codeHeaderHeight`, `inlineCodeRadius` and `borderWidth`, used by `MarkitAnswerView`.

## 0.4.0

- A long list or table that is still being written costs only its last items on each update, not the whole list. Parsing 200 items streamed in 60-character pieces went from about 125 to 3.5 ms, and a 300-row table from about 90 to 5 ms. The updates sent to the page or app are 25 to 45 times smaller.
- Open code sends and keeps only what is new. Streaming a 1,200-line block in 60-character pieces took the web worker 212 ms and sent the page 1,465 times the block's size in colour ranges; it now takes 3.4 ms and sends 4 times. On iOS and Android, where each update also rebuilt the whole block's document, it went from 29 to 3 ms.
- Answers that stream at the same time each continue their own code. They used to share one place to resume from and started over at every turn: two 1,200-line blocks went from 350 to 6 ms.
- Web: the worker hands the page only the new end of a growing list or table and the page joins it. The worker no longer keeps a second copy of the source or the last block. A source that is not an append always starts the stream over.
- Highlighted code and formulas are cached once for the whole process, not once for each thread that rendered.
- One footnote no longer makes every later update read the whole answer again: 66 to 4 ms for the same length of text.
- iOS: text is drawn without a text view until it is touched, changes, or VoiceOver reads it. It looks the same, and selecting, tapping links and copying work as before. Opening 60 mixed answers went from 4.0 to 1.0 seconds of main-thread time and they keep 63 MB instead of 153 (simulator).
- iOS: `MarkitPreparedAnswer` styles and lays out an answer on any thread for the look `MarkitInlineView.look(width:)` describes; `setDocument(_:)` then shows it.
- iOS: `MarkitTheme.tableColumns = .fitted` fits a table to its row, wrapping its cells, and scrolls it only when three or more columns would get too narrow to read. Links in table cells now open, cells can be selected, and paths in their inline code can wrap. Cell text starts at the top of its row.
- iOS: touching text that cannot be selected no longer creates a text view.
- Fixed `MARKITMATH0` showing in the text when a formula followed an unmatched backtick or touched a code span.
- Fixed extra indentation in an indented code fence while it streams, a link definition that kept working after the text that followed made it plain text, and a paragraph that split from a half-written table under it.

## 0.3.0

- Web: a fence that streams past 400 lines keeps its scrolling viewport, scroll position and visible rows; it was rebuilt on every update.
- Web: a new list item or table row parses and compares only what follows the finished ones, instead of the whole list or table.
- Web: code tokens carry a palette class (`mk-c-…`, coloured in `style.css`) instead of an inline style, and plain code is bare text. A host that overrides `pre span[style]` to switch themes now matches `pre :is(.mk-line, [class^=mk-c-], span[style])`.
- Web: rows behind a fold are not laid out until the fence is unfolded. Their text stays in the page to select, search and copy.
- Web: the rules that paint a selection beside inline math apply only to answers with inline math. They made every element of every answer check for a formula.
- Web: a finished message lets go of its parser state, markup and colour ranges once four newer ones have finished. A later `render` sends the whole source again.
- Web: a moving caret no longer re-reads the selection for every renderer on the page.
- Web: `render` resolves with `changed_from`, the first top-level block the frame may have changed, so a host can limit its own work to those blocks.
- Web: `codeRendering: 'webgpu'` draws again; it measured rows that were not on the page and always fell back.
- iOS: an update draws only the lines, cells and rows after the first change. Text, code, lists and tables that did not change keep their views, layout and scroll position.
- iOS: spans take 32 bytes instead of a dictionary each. `MarkitSpan.pngData` returns a formula's image without going through base64.
- iOS: a text view becomes selectable when it is first touched or read by assistive technology, so opening an answer no longer sets up selection for every block.
- iOS and Android: a finished answer lets go of its parser. A later `render` parses the whole source again.
- Android: rows that look the same keep their views and changed rows update in the views they have, so a growing code block or table keeps its place; every update rebuilt them.
- Android: a code line or table cell looks up only the spans over it, instead of every span in the answer.

## 0.2.2

- Web: a render with nothing selected no longer reads the document's selection, which made the browser bring style and layout up to date on every streamed update. The `selectionchange` listener records whether anything is selected; selected formulas are still marked as text streams.
- Web: `hostAttributes` names attributes the host sets on drawn elements (for example `['data-part']`); updating an element in place leaves them instead of removing them each streamed update.

## 0.2.1

- Export `LineHighlighter` from `@markit/web`, backed by the renderer's shared Wasm worker or in-process instance, with `setText`, `edit`, `tokens`, `setBudget`, `advance`, and `free`/`dispose`.
- Include the grammar highlighter in the web Wasm build by default so the package ships the incremental editor API.

## 0.2.0

- Add `LineHighlighter`, an incremental grammar highlighter for editors, with a line parse budget, `set_budget`, and `advance` for idle catch-up.
- Expose it from Rust, `markit-wasm` (JavaScript), the C ABI used by Swift, and Kotlin.
- Keep parser checkpoints every 32 lines and a bounded token-run cache, so a large file costs a small per-line cache instead of a full parse tree.
- Handles can move between threads and are used by one thread at a time.
