const range = (count: number) => Array.from({ length: count }, (_, index) => index);

export function mixed(parts: number, first = 0): string {
  return range(parts).map(at => first + at).map(part =>
    `## Part ${part}\n\nSome **bold** text, _emphasis_, \`inline\` and [a link](https://example.com/${part}). ${'Words that wrap over lines. '.repeat(6)}`
    + `\n\n- one\n- two\n  - nested ${part}\n\n> A quote with \`code\`.\n\n\`\`\`swift\nlet value${part} = [1, 2, 3].map { $0 * ${part} } // note\nprint(value${part})\n\`\`\`\n\n`,
  ).join('');
}

function chunks(text: string, size: number): string[] {
  return range(Math.ceil(text.length / size)).map(at => text.slice(at * size, (at + 1) * size));
}

/** What arrives from one update to the next, for answers of each kind. */
export const shapes: Readonly<Record<string, readonly string[]>> = {
  prose: chunks(range(24).map(at => `Paragraph ${at} has **bold** and \`code\` in it. ${'Words that wrap over lines, one after another. '.repeat(5)}\n\n`).join(''), 60),
  code: ['```ts\n', ...range(110).map(at => `export const step${at} = async (id: string) => (await load(id, { n: ${at} })) ?? null; // ${at}\n`)],
  list: range(110).map(at => `- item ${at} with \`code${at}\` and **bold** words that run on a little\n`),
  table: ['| name | value | note |\n| --- | ---: | --- |\n', ...range(110).map(at => `| row ${at} | ${at * 7} | \`note${at}\` text |\n`)],
  mixed: chunks(mixed(16), 60),
};

export const answers: readonly string[] = range(120).map(at => mixed(1 + at % 5, at));
