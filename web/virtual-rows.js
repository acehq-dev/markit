const LINE_HEIGHT = 22;
const MARGIN = 8;

/**
 * The rows in view of a very long fence, between two spacers. Text added while
 * the fence streams keeps the viewport, its scroll position and the rows that
 * did not change; scrolling builds only the rows that come into view.
 */
export class VirtualRows {
  #pre; #code; #top; #bottom; #rows; #first = 0; #last = 0; #gpu; #view; #disposed = false;

  constructor(pre, code, lines, gpu) {
    const doc = pre.ownerDocument, spacer = () => { const node = doc.createElement('span'); node.className = 'mk-spacer'; return node; };
    this.#pre = pre; this.#code = code; this.#gpu = gpu;
    this.#top = spacer(); this.#bottom = spacer();
    pre.dataset.markitBackend = 'dom';
    pre.classList.add('mk-virtual-code');
    code.replaceChildren(this.#top, this.#bottom);
    pre.addEventListener('scroll', () => this.#update(), { passive: true });
    this.#show(lines);
  }

  /** Shows `lines`, whose rows before `from` are the ones already shown. */
  grow(lines, from) {
    this.#view?.destroy(); this.#view = undefined;
    this.#show(lines, from);
  }

  destroy() { this.#disposed = true; this.#view?.destroy(); this.#view = undefined; }

  #show(lines, from = 0) {
    this.#code.style.minWidth = `${Math.min(4096, lines.width) + 7}ch`;
    this.#replace(lines, from);
    // Automatic GPU selection remains disabled until rendering benchmarks show
    // a benefit. Hosts can explicitly request it for large source views.
    if (this.#gpu) queueMicrotask(() => this.#attach(lines));
  }

  #replace(rows, from = 0) {
    this.#rows = rows;
    this.#cut(this.#first, Math.max(this.#first, Math.min(this.#last, from)));
    this.#update();
  }

  /** Drops the mounted rows outside `first..last`, which is inside what is mounted. */
  #cut(first, last) {
    for (; this.#first < first; this.#first++) this.#top.nextSibling.remove();
    for (; this.#last > last; this.#last--) this.#bottom.previousSibling.remove();
  }

  #update() {
    const pre = this.#pre, rows = this.#rows;
    const first = Math.min(rows.length, Math.max(0, Math.floor(pre.scrollTop / LINE_HEIGHT) - MARGIN));
    const last = Math.min(rows.length, first + Math.ceil((pre.clientHeight || 320) / LINE_HEIGHT) + 2 * MARGIN);
    if (first >= this.#last || last <= this.#first) { this.#cut(this.#last, this.#last); this.#first = this.#last = first; }
    else this.#cut(Math.max(first, this.#first), Math.min(last, this.#last));
    if (first < this.#first) { this.#top.after(...rows.slice(first, this.#first)); this.#first = first; }
    if (last > this.#last) { this.#bottom.before(...rows.slice(this.#last, last)); this.#last = last; }
    const above = `${first * LINE_HEIGHT}px`, below = `${(rows.length - last) * LINE_HEIGHT}px`;
    if (this.#top.style.height !== above) this.#top.style.height = above;
    if (this.#bottom.style.height !== below) this.#bottom.style.height = below;
  }

  #attach(lines) {
    if (this.#disposed || !this.#pre.isConnected) return;
    const swap = rows => { if (!this.#disposed) this.#replace(rows); };
    this.#gpu.attach(this.#pre, lines, swap, () => { this.#view = undefined; }).then(view => {
      if (!view || view.disposed) return;
      if (this.#disposed || this.#rows.source !== undefined && this.#rows !== lines || !this.#pre.isConnected) view.destroy(); else this.#view = view;
    });
  }
}
