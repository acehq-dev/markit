/** What the native side has been given of one answer. */
export interface Given {
  readonly name: number;
  /** The text and state the answer was mounted with. They never change: later text is sent, not rendered. */
  readonly markdown: string;
  readonly finished: boolean;
  sent: string;
  done: boolean;
}

let last = 0;

export function give(markdown: string, finished: boolean): Given {
  last += 1;
  return { name: last, markdown, finished, sent: markdown, done: finished };
}

/** Whether `markdown` is the same answer further on. Anything else is mounted as a new one, at its own size. */
export function continues(given: Given, markdown: string): boolean {
  return markdown.length === given.sent.length ? markdown === given.sent : markdown.startsWith(given.sent);
}

/** Sends what is new. */
export function send(
  given: Given,
  markdown: string,
  finished: boolean,
  append: (name: number, text: string, finished: boolean) => boolean,
): void {
  if (markdown.length === given.sent.length && finished === given.done) return;
  append(given.name, markdown.slice(given.sent.length), finished);
  given.sent = markdown;
  given.done = finished;
}
