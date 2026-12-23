/** Rows after the first `CHUNK` sit in groups of `CHUNK` that carry their size, so a folded fence
 * need not lay out the ones behind its fold (style.css). Their text stays there to select, search
 * and copy. */
const CHUNK = 50;
/** Characters wider than one column: a tab takes up to four, an East Asian character two. */
const WIDE = /\t|[\u1100-\u11ff\u2e80-\ud7ff\uf900-\uffef]/g;

function columns(line) {
  const text = line.replace(/\r?\n$/, '');
  let count = text.length;
  for (const [wide] of text.matchAll(WIDE)) count += wide === '\t' ? 3 : 1;
  return count;
}

/** The `mk-line` rows of a fence short enough to keep them all in the page. */
export class RowChunks {
  #code; #length = 0;
  constructor(code) { this.#code = code; }

  /** Shows `lines`, whose rows before `from` are the ones already shown. */
  show(lines, from) {
    this.#cut(from);
    while (this.#length < lines.length) {
      const start = this.#length, group = Math.floor(start / CHUNK), end = Math.min(lines.length, (group + 1) * CHUNK);
      const rows = lines.slice(start, end);
      if (group === 0) this.#code.append(...rows);
      else {
        const chunk = start % CHUNK ? this.#code.lastElementChild : this.#code.appendChild(this.#chunk(lines));
        chunk.append(...rows);
        if (end < lines.length) this.#size(chunk, lines, group * CHUNK, end);
      }
      this.#length = end;
    }
    const last = Math.ceil(this.#length / CHUNK) - 1;
    if (last > 0) this.#size(this.#code.lastElementChild, lines, last * CHUNK, this.#length);
  }

  #chunk(lines) {
    const chunk = this.#code.ownerDocument.createElement('span');
    chunk.className = lines.diff ? 'mk-rows mk-diff-rows' : 'mk-rows';
    return chunk;
  }

  #size(chunk, lines, from, end) {
    let width = 0;
    for (let index = from; index < end; index++) width = Math.max(width, columns(lines.source.slice(lines.starts[index], lines.starts[index + 1])));
    chunk.style.setProperty('--mk-rows', String(Math.min(end, lines.lines) - from));
    chunk.style.setProperty('--mk-columns', String(width));
  }

  #cut(keep) {
    if (keep >= this.#length) return;
    const code = this.#code, groups = Math.max(0, Math.ceil(keep / CHUNK) - 1);
    while (code.childElementCount > (groups ? CHUNK + groups : Math.min(keep, CHUNK))) code.lastElementChild.remove();
    if (groups) { const chunk = code.lastElementChild; while (chunk.childElementCount > keep - groups * CHUNK) chunk.lastElementChild.remove(); }
    this.#length = keep;
  }
}
