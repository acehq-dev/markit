// Deterministic answers in the shapes that stress streaming: each keeps one top-level block open.
import { longAnswer } from './answer.js';

const code = n => `  const value${n} = await queue.take("job-${n}", { limit: ${n * 3}, retry: true }); // step ${n}`;
export const fence = lines => `Here is the file.\n\n\`\`\`ts title="src/queue.ts"\nexport async function drain(queue: Queue) {\n${Array.from({ length: lines }, (_, n) => code(n)).join('\n')}\n}\n\`\`\`\n\nThat is all.\n`;
export const list = items => `What changed:\n\n${Array.from({ length: items }, (_, n) => `- **Item ${n}** moves \`src/queue-${n}.ts\` behind the limit, see [the notes](https://example.com/n/${n}) for why`).join('\n')}\n\nDone.\n`;
export const table = rows => `| name | limit | p95 | note |\n| --- | ---: | ---: | --- |\n${Array.from({ length: rows }, (_, n) => `| queue-${n} | ${n * 7} | ${(n * 1.3).toFixed(1)} | \`shed ${n}\` older work |`).join('\n')}\n\nDone.\n`;
export const diff = lines => `\`\`\`diff\n@@ -1,${lines} +1,${lines} @@\n${Array.from({ length: lines }, (_, n) => `${['-', '+', ' '][n % 3]}${code(n)}`).join('\n')}\n\`\`\`\n`;

export const shapes = {
  mixed: () => longAnswer(),
  fence300: () => fence(300),
  fence1200: () => fence(1200),
  diff300: () => diff(300),
  list250: () => list(250),
  table250: () => table(250),
};
