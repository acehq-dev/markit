// A long list or table is one block, open until something else starts. Parsing and comparing all
// of it for each new item makes the work grow with the list, so the items that are finished are
// left alone: only the markup after the last of them is parsed and compared.
import { morphFrom } from './dom-morph.js';

/** Shorter blocks are quick to compare whole. */
const WORTH_IT = 1500;
const LIST = /^<(?:ul|ol)\b[^>]*>/;
const TABLE = /^<table\b[^>]*><thead>/;
const ITEM = /<(\/?)li(?=[\s>])/g;
const ROW = /<(\/?)tr(?=[\s>])/g;

/** The element whose children are the items: a list, or a table's body. */
function itemsOf(root) {
  const first = root.firstElementChild;
  if (first?.localName === 'table') return first.tBodies[0];
  return first?.localName === 'ul' || first?.localName === 'ol' ? first : undefined;
}

export class GrowingBlock {
  #block; #items; #last; #count = 0; #codes = 0; #open; #prefix = ''; #tag;
  constructor(block) { this.#block = block; }

  /** Notes how much of `html`, now drawn, is finished: every item but the last. */
  advance(html) {
    if (html.length < WORTH_IT) return;
    if (!html.startsWith(this.#prefix)) this.#reset();
    let from = this.#prefix.length;
    if (!from) {
      const list = LIST.exec(html);
      if (list) { this.#open = list[0]; this.#tag = ITEM; }
      else {
        const body = TABLE.test(html) ? html.indexOf('<tbody>') : -1;
        if (body === -1) return;
        this.#open = '<table><tbody>'; this.#tag = ROW;
      }
      from = list ? list[0].length : html.indexOf('<tbody>') + 7;
    }
    const tag = this.#tag;
    let depth = 0, closed = 0, done = 0, count = this.#count, end = from;
    tag.lastIndex = from;
    for (let match = tag.exec(html); match; match = tag.exec(html)) {
      if (match[1]) { if (--depth === 0) { closed++; end = tag.lastIndex + 1; } else if (depth < 0) break; }
      else if (depth++ === 0 && closed) { done = end; count = this.#count + closed; }
    }
    if (!done) return;
    // Markup the parser moved (a stray `<tr>` in a cell) does not line up with its elements.
    const items = this.#items ?? itemsOf(this.#block);
    if (!items || items.childElementCount !== this.#count + closed + (depth > 0 ? 1 : 0)) return;
    const last = this.#last ? nth(this.#last, count - this.#count) : items.children[count - 1];
    if (!last) return;
    this.#codes += html.slice(from, done).split('data-markit-code="').length - 1;
    this.#items = items; this.#last = last; this.#count = count; this.#prefix = html.slice(0, done);
  }

  /** Brings the block to `html` from the first unfinished item on; false when it must be compared whole.
   * `sameCode(index)` tells whether a code section is as it was drawn. */
  update(html, sameCode, hooks) {
    if (!this.#count) return false;
    let live = this.#items;
    if (!html.startsWith(this.#prefix) || this.#last.parentNode !== live || !this.#block.contains(live)) { this.#reset(); return false; }
    for (let index = 0; index < this.#codes; index++) if (!sameCode(index)) { this.#reset(); return false; }
    const template = this.#block.ownerDocument.createElement('template');
    template.innerHTML = this.#open + html.slice(this.#prefix.length);
    let wanted = itemsOf(template.content);
    if (!wanted) { this.#reset(); return false; }
    morphFrom(live, this.#last.nextSibling, wanted.firstChild, hooks);
    while (live !== this.#block) {
      morphFrom(live.parentNode, live.nextSibling, wanted.nextSibling, hooks);
      live = live.parentNode; wanted = wanted.parentNode;
    }
    return true;
  }

  #reset() { this.#items = this.#last = this.#open = this.#tag = undefined; this.#count = this.#codes = 0; this.#prefix = ''; }
}

function nth(node, steps) {
  for (; node && steps > 0; steps--) node = node.nextElementSibling;
  return node;
}
