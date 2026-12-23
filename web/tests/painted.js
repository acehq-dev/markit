/** What each `mk-line` row of an attached element shows: its classes and numbers, and its text
 * split where the painted colour or the wrapper changes. Markup may differ; the picture may not. */
export function paintedRows(root) {
  return [...root.querySelectorAll('.mk-line')].map(line => {
    const runs = [], walker = document.createTreeWalker(line, NodeFilter.SHOW_TEXT);
    for (let text = walker.nextNode(); text; text = walker.nextNode()) {
      const color = getComputedStyle(text.parentElement).color, last = runs.at(-1);
      if (last?.color === color) last.text += text.data; else runs.push({ color, text: text.data });
    }
    const wrapper = line.matches('[class*=mk-diff-]') ? line.firstElementChild : null;
    return { runs, className: line.className, data: { ...line.dataset }, wrapper: wrapper && [wrapper.localName, wrapper.dataset.new ?? ''] };
  });
}
