import { codeLines, firstChangedLine } from './code-lines.js';
import { RowChunks } from './row-chunks.js';
import { VirtualRows } from './virtual-rows.js';

/** Fences longer than this draw only the rows in view. */
const DOM_ROWS = 400;
const COPIED_MS = 1500;
/** A fence only this many lines past `collapseAfter` shows whole; folding it would hide almost nothing. */
const COLLAPSE_SLACK = 2;
let ids = 0;

function element(doc, tag, className) {
  const node = doc.createElement(tag);
  if (className) node.className = className;
  return node;
}

/** Any row with an old or new line number: hunk headers gave numbers. */
function numbered(diff) {
  for (let at = 3; at < diff.length; at += 3) if (diff[at] || diff[at + 1]) return true;
  return false;
}

/**
 * One fenced code block: header (file or language, a diff's +/− counts, Copy
 * with an announced status), highlighted rows, line numbers from
 * `lineNumbersFrom` lines, and a fold after `collapseAfter` lines. Streaming
 * text grows it in place from the first changed line.
 */
export class CodeView {
  #section; #options; #doc; #info; #lines; #counts; #source = '';
  #pre; #code; #added; #removed; #status; #button; #toggle; #rows; #virtual;
  #expanded = false; #timer; #destroyed = false;

  /** `options`: `{ lineNumbersFrom, collapseAfter, codeRendering, gpu }`. */
  constructor(section, payload, options) {
    this.#section = section;
    this.#options = options;
    this.#doc = section.ownerDocument;
    if (payload) this.#build(payload);
  }

  get section() { return this.#section; }
  /** Full fence text, also when only part of it is drawn. */
  get source() { return this.#source; }

  #build(payload) {
    const doc = this.#doc, { info } = payload;
    const header = element(doc, 'header'), title = element(doc, 'span', 'mk-code-title');
    if (info.file) {
      // The path truncates from its start in CSS; <bdi> keeps it reading left to right.
      title.title = info.file;
      const bdi = element(doc, 'bdi'); bdi.textContent = info.file; title.append(bdi);
    } else title.textContent = info.language || 'text';
    header.append(title);
    if (info.diff) {
      const stat = element(doc, 'span', 'mk-diff-stat');
      this.#added = element(doc, 'span', 'mk-diff-added');
      this.#removed = element(doc, 'span', 'mk-diff-removed');
      stat.append(this.#added, ' ', this.#removed);
      header.append(stat);
    }
    const button = this.#button = element(doc, 'button');
    button.type = 'button'; button.dataset.markitCopy = ''; button.setAttribute('aria-label', 'Copy code'); button.textContent = 'Copy';
    const status = this.#status = element(doc, 'span', 'mk-copy-status');
    status.setAttribute('role', 'status');
    header.append(button, status);
    this.#pre = element(doc, 'pre');
    this.#code = element(doc, 'code', `language-${info.language}`);
    this.#pre.append(this.#code);
    this.#section.append(header, this.#pre);
    this.#info = info;
    this.#show(codeLines(payload.source, payload.ranges, payload.diff ?? null, doc), 0);
  }

  /** Same fence with more (or changed) text: rebuild rows from the first that
   * differs. False when it must be rebuilt instead, because its kind changed. */
  grow(payload) {
    const a = this.#info, old = this.#lines;
    if (!old || typeof payload?.source !== 'string') return false;
    const b = payload.info;
    if (a.language !== b.language || a.diff !== b.diff || a.file !== b.file) return false;
    const next = codeLines(payload.source, payload.ranges, payload.diff ?? null, this.#doc, old, payload.same);
    payload.same = undefined;
    if (this.#virtual && next.length <= DOM_ROWS) return false;
    this.#show(next, firstChangedLine(old, next));
    return true;
  }

  /** Draws `lines`, whose rows before `from` are the ones already shown. */
  #show(lines, from) {
    this.#lines = lines; this.#source = lines.source;
    this.#counts = { lines: lines.lines, diff: lines.diff && { added: lines.diff[0], removed: lines.diff[1], numbered: numbered(lines.diff) } };
    if (lines.length <= DOM_ROWS) (this.#rows ??= new RowChunks(this.#code)).show(lines, from);
    else if (this.#virtual) this.#virtual.grow(lines, from);
    else {
      this.#rows = undefined;
      this.#virtual = new VirtualRows(this.#pre, this.#code, lines, this.#options.codeRendering === 'webgpu' ? this.#options.gpu : undefined);
    }
    this.#chrome();
  }

  /** The message is finished: lets go of what only growing needs. A long fence still draws from it. */
  rest() { if (!this.#virtual) this.#lines = undefined; }

  /** Header counts, line-number visibility and the fold. */
  #chrome() {
    const section = this.#section, { lines, diff } = this.#counts, options = this.#options;
    if (diff) {
      const added = `+${diff.added}`, removed = `−${diff.removed}`;
      if (this.#added.textContent !== added) this.#added.textContent = added;
      if (this.#removed.textContent !== removed) this.#removed.textContent = removed;
    }
    const numbers = diff ? diff.numbered : lines >= (options.lineNumbersFrom ?? 1);
    if (numbers) delete section.dataset.numbers; else if (section.dataset.numbers !== 'off') section.dataset.numbers = 'off';
    const limit = options.collapseAfter;
    const long = !this.#virtual && Number.isFinite(limit) && lines > limit + COLLAPSE_SLACK;
    if (!long) {
      if (this.#toggle) { this.#toggle.remove(); this.#toggle = undefined; delete section.dataset.collapsed; }
      return;
    }
    if (!this.#toggle) {
      const toggle = this.#toggle = element(this.#doc, 'button', 'mk-code-toggle');
      toggle.type = 'button'; toggle.dataset.markitToggle = '';
      this.#pre.id ||= `mk-code-${++ids}`;
      toggle.setAttribute('aria-controls', this.#pre.id);
      section.style.setProperty('--mk-collapse-lines', String(limit));
      section.append(toggle);
    }
    const collapsed = !this.#expanded;
    const label = collapsed ? `Show all ${lines} lines` : 'Collapse';
    if (this.#toggle.textContent !== label) this.#toggle.textContent = label;
    this.#toggle.setAttribute('aria-expanded', String(!collapsed));
    if (collapsed) section.dataset.collapsed = ''; else delete section.dataset.collapsed;
  }

  /** Shows the whole fence, or folds it again. */
  toggle() {
    this.#expanded = !this.#expanded;
    if (this.#counts) this.#chrome();
  }

  /** Copy feedback on the button, announced through the status region. */
  copied() {
    clearTimeout(this.#timer);
    const show = done => {
      this.#button.textContent = done ? 'Copied' : 'Copy';
      this.#button.setAttribute('aria-label', done ? 'Copied' : 'Copy code');
      this.#button.toggleAttribute('data-copied', done);
      this.#status.textContent = done ? 'Copied to clipboard' : '';
    };
    show(true);
    this.#timer = setTimeout(() => { if (!this.#destroyed) show(false); }, COPIED_MS);
  }

  destroy() {
    this.#destroyed = true;
    clearTimeout(this.#timer);
    this.#virtual?.destroy();
  }
}
