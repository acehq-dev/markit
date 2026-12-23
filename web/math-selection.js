// Selecting across math. Formulas are SVG, which has no text for the browser
// to select or paint, and a tall formula makes Chrome paint the selection on the
// words beside it as tall as the whole line. So:
// - a formula the selection touches gets `data-selected` and is painted in the
//   selection colour (style.css);
// - the selection is mirrored into the `markit-selection` custom highlight,
//   which paints at the height of the text; style.css shows it instead of the
//   native highlight in lines that hold inline math;
// - double-clicking a formula selects all of it.

const HIGHLIGHT = 'markit-selection';
const MATH = '.mk-math';
/** One selectionchange listener per document, shared by its renderers. It also
 * records whether anything is selected: reading the selection makes the browser
 * bring style and layout up to date, so a render with nothing selected skips it.
 * A selection made between renders is marked by the listener when it fires. */
const documents = new WeakMap();

export class MathSelection {
  #root; #marked = new Set(); #shared; #inline = false;
  constructor(root, signal) {
    this.#root = root;
    const doc = root.ownerDocument, view = doc.defaultView;
    root.addEventListener('dblclick', event => {
      const formula = event.target.closest?.(MATH);
      if (!formula || !root.contains(formula)) return;
      const range = doc.createRange();
      range.selectNode(formula);
      const selection = doc.getSelection();
      selection?.removeAllRanges();
      selection?.addRange(range);
    }, { signal });
    let shared = documents.get(doc);
    if (!shared) {
      const members = new Set();
      // `selected` starts unknown (true), so the first refresh reads the real selection.
      const changed = () => {
        const selected = shared.selected, ranges = selectedRanges(doc, shared);
        // A moving caret selects nothing and changes nothing.
        if (!ranges.length && !selected) return;
        mirror(doc, ranges);
        for (const member of members) member.mark(ranges);
      };
      shared = { members, changed, selected: true };
      doc.addEventListener('selectionchange', changed);
      documents.set(doc, shared);
    }
    shared.members.add(this);
    this.#shared = shared;
    signal.addEventListener('abort', () => {
      shared.members.delete(this);
      if (shared.members.size) return;
      doc.removeEventListener('selectionchange', shared.changed);
      documents.delete(doc);
      view?.CSS?.highlights?.delete(HIGHLIGHT);
    }, { once: true });
  }
  /** Turns on the selection rules for lines with inline formulas. They cost every element of the
   * answer a look for a formula around it, so only answers that have one carry them. */
  drawn(html) {
    const view = this.#root.ownerDocument.defaultView;
    if (!this.#inline && html.includes('class="mk-math"') && view?.CSS?.highlights && view.Highlight) {
      this.#inline = true; this.#root.classList.add('mk-highlights');
    }
  }
  /** Marks the formulas the selection touches. Rendering replaces marked nodes, so it calls this again. */
  refresh() {
    if (!this.#shared.selected && !this.#marked.size) return;
    this.mark(selectedRanges(this.#root.ownerDocument, this.#shared));
  }
  /** Marks the formulas that `selected`, the document's selected ranges, touch. */
  mark(selected) {
    const ranges = selected.filter(range => range.intersectsNode(this.#root));
    if (!ranges.length && !this.#marked.size) return;
    const next = new Set();
    if (ranges.length) {
      for (const formula of this.#root.querySelectorAll(MATH)) {
        if (ranges.some(range => range.intersectsNode(formula))) next.add(formula);
      }
    }
    for (const formula of this.#marked) if (!next.has(formula)) formula.removeAttribute('data-selected');
    for (const formula of next) if (!formula.hasAttribute('data-selected')) formula.setAttribute('data-selected', '');
    this.#marked = next;
  }
}

/** The document's selected ranges; records in `shared` whether there were any. */
function selectedRanges(doc, shared) {
  const selection = doc.getSelection();
  shared.selected = Boolean(selection && !selection.isCollapsed);
  if (!shared.selected) return [];
  return Array.from({ length: selection.rangeCount }, (_, index) => selection.getRangeAt(index));
}

/** Copies the selection into the custom highlight; ranges are copies so the highlight never aliases the selection. */
function mirror(doc, ranges) {
  const view = doc.defaultView, registry = view?.CSS?.highlights;
  if (!registry || !view.Highlight) return;
  if (ranges.length) registry.set(HIGHLIGHT, new view.Highlight(...ranges.map(range => range.cloneRange())));
  else registry.delete(HIGHLIGHT);
}
