// Brings a live subtree in line with freshly parsed markup, keeping every node
// that still fits. Streaming text then changes a text node's data instead of
// replacing the block, so selection, focus, scroll positions and element
// identity survive. Work is proportional to the subtree, which is only ever
// the open block or a block that changed.

const HTML = 'http://www.w3.org/1999/xhtml';
/** Elements a renderer changes after insertion, and the attributes that identify them. */
const HOSTED = {
  img: ['data-markit-src', 'alt'],
  source: ['data-markit-srcset', 'media', 'type'],
  video: ['data-markit-src'],
  input: ['type', 'checked', 'data-markit-task', 'data-markit-task-offset'],
};
const DIAGRAM = ['class', 'data-markit-diagram', 'data-markit-diagram-source'];

/**
 * `hooks.code(live, next)` keeps a code section in place (true) or lets it be
 * replaced. `hooks.added(node)` hydrates inserted nodes; `hooks.removed(node)`
 * releases what removed nodes own. `hooks.kept` names attributes the host sets
 * on drawn elements: an element updated in place keeps them.
 */
export function morphChildren(parent, next, hooks) { morphFrom(parent, parent.firstChild, next.firstChild, hooks); }

/** The same for the children of `parent` from `live` on, which become `wanted` and its next siblings. */
export function morphFrom(parent, live, wanted, hooks) {
  while (wanted) {
    const following = wanted.nextSibling;
    if (live && morphNode(live, wanted, hooks)) live = live.nextSibling;
    else {
      parent.insertBefore(wanted, live);
      if (live) { const stale = live; live = live.nextSibling; stale.remove(); hooks.removed(stale); }
      hooks.added(wanted);
    }
    wanted = following;
  }
  while (live) { const stale = live; live = live.nextSibling; stale.remove(); hooks.removed(stale); }
}

/** Updates `live` to match `wanted` in place; false when it must be replaced. */
function morphNode(live, wanted, hooks) {
  if (live.nodeType !== wanted.nodeType) return false;
  if (live.nodeType !== 1) {
    if (live.nodeValue !== wanted.nodeValue) live.nodeValue = wanted.nodeValue;
    return true;
  }
  if (live.localName !== wanted.localName || live.namespaceURI !== wanted.namespaceURI) return false;
  // Math and other foreign markup is replaced whole; it changes as a unit.
  if (live.namespaceURI !== HTML) return live.isEqualNode(wanted);
  if (wanted.localName === 'section' && wanted.hasAttribute('data-markit-code')) {
    return live.hasAttribute('data-markit-code') && hooks.code(live, wanted);
  }
  const hosted = HOSTED[wanted.localName];
  // The host resolves media into `src`/`srcset` and task boxes are enabled for it;
  // the element stays while what it shows holds, and a different one starts again.
  if (hosted) return hosted.every(name => live.getAttribute(name) === wanted.getAttribute(name));
  if (wanted.localName === 'div' && wanted.hasAttribute('data-markit-diagram') && live.hasAttribute('data-requested')) {
    // A diagram the host was asked to draw keeps its drawing and hidden fallback.
    return DIAGRAM.every(name => live.getAttribute(name) === wanted.getAttribute(name));
  }
  syncAttributes(live, wanted, hooks.kept);
  morphChildren(live, wanted, hooks);
  return true;
}

function syncAttributes(live, wanted, kept) {
  if (!wanted.hasAttributes() && !live.hasAttributes()) return;
  for (const { name, value } of wanted.attributes) if (live.getAttribute(name) !== value) live.setAttribute(name, value);
  if (live.attributes.length === wanted.attributes.length) return;
  for (const name of live.getAttributeNames()) if (!wanted.hasAttribute(name) && !kept?.has(name)) live.removeAttribute(name);
}
