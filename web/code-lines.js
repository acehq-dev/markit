import { color } from './highlight.js';

const KINDS = ['context', 'addition', 'deletion', 'hunk', 'meta'];
const WRAPPERS = ['span', 'ins', 'del', 'span', 'span'];
/** The light colour of plain code. Rows carry it (style.css), so plain runs are bare text. */
const PLAIN = 0x24292f;

/** Last index of the ascending `starts` that is at or before `at`. */
function lineAt(starts, at) {
  let lo = 0, hi = starts.length;
  while (lo < hi) { const mid = (lo + hi) >>> 1; if (starts[mid] <= at) lo = mid + 1; else hi = mid; }
  return lo - 1;
}

// Keep ranges packed. Only the visible window becomes DOM nodes. Line starts
// are UTF-16 offsets, just like the packed run endpoints from Rust. `diff` is
// the packed rows from Rust (`[additions, deletions, kind, old+1, new+1, ...]`)
// for a diff fence; it decides each row's tint, <ins>/<del> and line numbers.
// `previous` is an earlier result: text that extends it is only read from there.
// `same` says how much of the ranges and rows an update kept from which ones.
export function codeLines(source, words, diff = null, doc = globalThis.document, previous = null, same = null) {
  const grown = previous !== null && source.startsWith(previous.source);
  const starts = grown ? previous.starts.slice() : [0];
  const known = starts.length - 1;
  for (let at = source.indexOf('\n', grown ? previous.source.length : 0); at !== -1; at = source.indexOf('\n', at + 1)) starts.push(at + 1);
  const firstRun = 3 + words[2];
  const count = (words.length - firstRun) / 3;
  const diffRows = diff ? (diff.length - 2) / 3 : 0;
  const runAt = from => {
    let lo = 0, hi = count;
    while (lo < hi) { const mid = (lo + hi) >>> 1; if (words[firstRun + mid * 3] <= from) lo = mid + 1; else hi = mid; }
    return lo;
  };
  const endOf = index => starts[index + 1] ?? source.length;
  /** Calls `each(text, light, dark)` for the runs of one line. */
  const runs = (index, each) => {
    const end = endOf(index);
    let at = starts[index];
    for (let run = runAt(at); run < count && at < end; run++) {
      const offset = firstRun + run * 3, to = Math.min(end, words[offset]);
      each(source.slice(at, to), words[offset + 1], words[offset + 2]);
      at = to;
    }
  };
  const row = index => {
    const line = doc.createElement('span');
    let parent = line;
    if (!diff) { line.className = 'mk-line'; line.dataset.line = index + 1; }
    else if (index < diffRows) {
      const at = 2 + index * 3, kind = diff[at], old = diff[at + 1], next = diff[at + 2];
      line.className = `mk-line mk-diff-${KINDS[kind] ?? 'context'}`;
      if (old) line.dataset.old = old - 1;
      parent = doc.createElement(WRAPPERS[kind] ?? 'span');
      if (next) parent.dataset.new = next - 1;
      line.append(parent);
    } else line.className = 'mk-line mk-diff-context';
    runs(index, (text, light) => {
      if (light === PLAIN) { parent.append(text); return; }
      const span = doc.createElement('span');
      span.className = `mk-c-${color(light).slice(1)}`;
      span.textContent = text; parent.append(span);
    });
    return line;
  };
  let width = grown ? previous.width : 0;
  for (let i = grown ? known : 0; i < starts.length; i++) width = Math.max(width, endOf(i) - starts[i]);
  const ends = source === '' || source.endsWith('\n');
  return {
    length: starts.length,
    /** Lines with text, not counting the empty one after a final newline. */
    lines: starts.length - (ends ? 1 : 0),
    width, row, runs, slice: (from, to) => Array.from({ length: to - from }, (_, i) => row(from + i)),
    source, words, starts, firstRun, count, diff, diffRows, same,
  };
}

/** Whether `b` is an update of exactly the ranges in `a`. */
const keptFrom = (a, b) => b.same?.ranges === a.words;

/** Offset of the first character whose text or colour differs. */
function firstChange(a, b) {
  const kept = keptFrom(a, b) ? (b.same.words - b.firstRun) / 3 : 0;
  let at = kept ? b.words[b.same.words - 3] : 0;
  for (let ra = kept, rb = kept; ra < a.count && rb < b.count;) {
    const oa = a.firstRun + ra * 3, ob = b.firstRun + rb * 3;
    if (a.words[oa + 1] !== b.words[ob + 1] || a.words[oa + 2] !== b.words[ob + 2]) break;
    const ea = a.words[oa], eb = b.words[ob];
    at = Math.min(ea, eb);
    if (ea === at) ra++;
    if (eb === at) rb++;
  }
  if (b.source.startsWith(a.source)) return Math.min(at, a.source.length);
  let same = 0;
  while (same < at && a.source.charCodeAt(same) === b.source.charCodeAt(same)) same++;
  return same;
}

/** First line whose text, colors or diff row differ between two `codeLines` results. */
export function firstChangedLine(a, b) {
  if (!a.diff !== !b.diff) return 0;
  const change = firstChange(a, b);
  const line = change === a.source.length && change === b.source.length ? b.length : Math.min(lineAt(b.starts, change), a.length);
  if (!a.diff) return line;
  const rows = keptFrom(a, b) && b.same.diff ? (b.same.diff - 2) / 3 : 0;
  for (let index = rows; index < line; index++) {
    if ((index < a.diffRows) !== (index < b.diffRows)) return index;
    if (index >= a.diffRows) return line;
    const at = 2 + index * 3;
    if (a.diff[at] !== b.diff[at] || a.diff[at + 1] !== b.diff[at + 1] || a.diff[at + 2] !== b.diff[at + 2]) return index;
  }
  return line;
}
