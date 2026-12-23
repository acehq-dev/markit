// Request handling shared by the Web Worker and the in-process engine. It takes
// the wasm-bindgen module as an argument, so both run exactly the same code.

const decoder = new TextDecoder();
const MAX_SOURCE = 8 * 1024 * 1024;

/** MKWP version 3. Packed ranges are copied out so string lengths need not be aligned. A block
 * that grew has only what follows the `keep` parts the page holds; `joinBlocks` puts it together. */
export function decodeWebPatch(bytes) {
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  let cursor = 0;
  const u32 = () => {
    const value = view.getUint32(cursor, true);
    cursor += 4;
    return value;
  };
  const text = () => {
    const len = u32();
    const value = decoder.decode(bytes.subarray(cursor, cursor + len));
    cursor += len;
    return value;
  };
  const words = () => {
    const count = u32(), from = cursor;
    cursor += count * 4;
    // Little-endian, as Wasm and every browser are; `slice` copies to an aligned start.
    return new Uint32Array(bytes.slice(from, cursor).buffer);
  };
  if (decoder.decode(bytes.subarray(0, 4)) !== 'MKWP') throw new Error('Bad web patch');
  cursor = 4;
  if (u32() !== 3) throw new Error('Unsupported web patch');
  const patch = {
    replace_from: u32(),
    finalized: u32() !== 0,
    source_bytes: u32(),
    parsed_bytes: u32(),
    blocks: [],
  };
  const blocks = u32();
  for (let blockIndex = 0; blockIndex < blocks; blockIndex++) {
    const keep = u32(), html = text(), keepCodes = u32();
    const codes = [];
    const codeCount = u32();
    for (let codeIndex = 0; codeIndex < codeCount; codeIndex++) {
      const flags = u32();
      const code = { start: u32(), end: u32(), info: { language: text(), diff: (flags & 2) !== 0 } };
      if (flags & 4) code.info.file = text();
      if (flags & 1) code.source = text();
      code.keep = u32();
      code.ranges = words();
      // [additions, deletions, then kind, old + 1, new + 1 per line]
      if (flags & 8) { code.keepDiff = u32(); code.diff = words(); }
      codes.push(code);
    }
    patch.blocks.push({ keep, html, keepCodes, codes });
  }
  if (cursor !== bytes.byteLength) throw new Error('Truncated web patch');
  return patch;
}

/** `next` after the first `keep` words of `last`. */
function joinWords(last, keep, next) {
  if (!keep) return next;
  const words = new Uint32Array(keep + next.length);
  words.set(last.subarray(0, keep));
  words.set(next, keep);
  return words;
}

function joinCode(last, code, markdown) {
  const { info, keep, keepDiff = 0 } = code;
  const joined = { info, source: code.source ?? markdown.slice(code.start, code.end), ranges: joinWords(last?.ranges, keep, code.ranges) };
  if (code.diff) {
    // The two totals lead every update.
    joined.diff = keepDiff ? joinWords(last.diff, keepDiff, code.diff.subarray(2)) : code.diff;
    joined.diff.set(code.diff.subarray(0, 2));
  }
  if (keep) joined.same = { ranges: last.ranges, words: keep, diff: keepDiff };
  return joined;
}

/** The whole blocks of `patch`, which `markdown` gave, for a page that holds `held`. */
export function joinBlocks(held, patch, markdown) {
  return patch.blocks.map((block, at) => {
    const last = held[patch.replace_from + at], { keep, keepCodes } = block;
    const html = !keep ? block.html : keep === last.html.length ? last.html + block.html : last.html.slice(0, keep) + block.html;
    const codes = block.codes.map((code, index) => joinCode(last?.codes?.[keepCodes + index], code, markdown));
    return { html, codes: keepCodes ? last.codes.slice(0, keepCodes).concat(codes) : codes };
  });
}

/** Buffers a patch can hand over instead of copying. */
export function patchTransfers(patch) {
  const transfers = [];
  for (const block of patch.blocks) {
    for (const code of block.codes ?? []) {
      transfers.push(code.ranges.buffer);
      if (code.diff) transfers.push(code.diff.buffer);
    }
  }
  return transfers;
}

const resync = () => Object.assign(new Error('Markit stream out of sync'), { code: 'resync' });

/**
 * Renderer streams multiplexed over one Wasm instance. `wasm` is the initialized
 * wasm-bindgen module (`MarkdownStream`, `highlightCodePacked`). `loadGrammar`
 * lazily initializes the grammar module for LineHighlighter and `grammar: true`
 * highlighting; rendering never calls it. `handle` answers one request:
 * `{ result, transfers }`, or undefined for a release.
 */
export function createMarkitCore(wasm, loadGrammar) {
  /** stream id -> { stream, flavor, length: UTF-16 units of its source } */
  const streams = new Map();
  /** highlighter id -> wasm LineHighlighter */
  const highlighters = new Map();
  let nextHighlighter = 0;
  const release = id => {
    streams.get(id)?.stream.free();
    streams.delete(id);
  };
  const render = data => {
    let entry = streams.get(data.stream);
    if (data.append !== undefined) {
      // An append continues the source this stream last rendered.
      if (!entry || typeof data.append !== 'string') throw resync();
    } else if (typeof data.source !== 'string') throw new Error('Invalid or oversized document');
    const flavor = data.flavor ?? 'default';
    if (entry && entry.flavor !== flavor) {
      // A stream renders one flavour; another starts it over from the full source.
      release(data.stream); entry = undefined;
      if (data.append !== undefined) throw resync();
    }
    if (!entry) {
      entry = { stream: flavor === 'default' ? wasm.MarkdownStream.web() : wasm.MarkdownStream.webFlavor(flavor), length: 0, flavor };
      streams.set(data.stream, entry);
    }
    let delta;
    if (data.append !== undefined) delta = data.append;
    else { if (entry.length) { entry.stream.reset(); entry.length = 0; } delta = data.source; }
    if (entry.length + delta.length > MAX_SOURCE) throw new Error('Invalid or oversized document');
    const packed = entry.stream.appendPacked(delta, !!data.finalized);
    entry.length += delta.length;
    return decodeWebPatch(packed);
  };
  const highlighter = data => {
    const line = highlighters.get(data.highlighter);
    if (!line) throw new Error('Closed line highlighter');
    return line;
  };
  const handleLine = async data => {
    switch (data.type) {
      case 'lineNew': {
        const grammar = await loadGrammar();
        if (typeof grammar.LineHighlighter !== 'function') {
          throw new Error('The grammar Wasm build has no LineHighlighter');
        }
        const id = ++nextHighlighter;
        highlighters.set(id, new grammar.LineHighlighter(data.language));
        return id;
      }
      case 'lineSetText':
        highlighter(data).setText(data.text);
        return undefined;
      case 'lineEdit':
        highlighter(data).edit(data.startLine, data.removedLines, data.inserted);
        return undefined;
      case 'lineTokens':
        return JSON.parse(highlighter(data).tokens(data.startLine, data.endLine));
      case 'lineSetBudget':
        highlighter(data).setBudget(data.budget);
        return undefined;
      case 'lineAdvance':
        return highlighter(data).advance(data.maxLines);
      case 'lineFree': {
        const line = highlighters.get(data.highlighter);
        if (line) { highlighters.delete(data.highlighter); line.free(); }
        return undefined;
      }
      default:
        throw new Error(`Unknown line highlighter request: ${data.type}`);
    }
  };
  const handle = async data => {
    if (data.type === 'release') { release(data.stream); return undefined; }
    if (data.type === 'highlight') {
      if (data.grammar) {
        const grammar = await loadGrammar();
        return { result: JSON.parse(grammar.highlightGrammar(data.source, data.language)), transfers: [] };
      }
      const ranges = wasm.highlightCodePacked(data.source, data.language);
      return { result: ranges, transfers: [ranges.buffer] };
    }
    if (typeof data.type === 'string' && data.type.startsWith('line')) {
      return { result: await handleLine(data), transfers: [] };
    }
    try {
      const patch = render(data);
      return { result: patch, transfers: patchTransfers(patch) };
    } catch (error) {
      // A failed stream starts over; a resync keeps it for the full resend.
      if (error?.code !== 'resync') release(data.stream);
      throw error;
    }
  };
  return { handle, streams: () => streams.size, highlighters: () => highlighters.size };
}
