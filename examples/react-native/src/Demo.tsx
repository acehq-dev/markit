import { highlightMarkit, Markit, type MarkitTheme } from '@markit/react-native';
import { useEffect, useRef, useState } from 'react';
import { ScrollView, StyleSheet, Text, View } from 'react-native';
import { answers, mixed } from './texts';

const everything = `# Everything

Some **bold**, _emphasis_, \`inline/code.ts\` and [a link](https://example.com). The area is \\(\\pi r^2\\).

- one
- two
  - nested, with words that go on for long enough to wrap onto another line of the page

> [!WARNING]
> Take care.

\`\`\`ts
const a = 1; // note
await load("x", { retries: 3, timeout: 1000, signal: controller.signal, headers: { accept: "text/plain" } });
\`\`\`

\`\`\`mermaid
graph TD; A-->B
\`\`\`

| name | value | note |
| --- | ---: | --- |
| \`a/b/c.ts\` | 12 | fine |
| b | 7 | **bold** |

- [ ] open
- [x] done
`;

const source = 'const name = "markit"; // drawn by React Native';

function coloured(text: string, runs: readonly number[], dark: boolean) {
  const parts = [];
  let at = 0;
  for (let run = 0; run < runs.length; run += 4) {
    const [start, end] = [runs[run]!, runs[run + 1]!];
    const color = `#${runs[run + (dark ? 3 : 2)]!.toString(16).padStart(6, '0')}`;
    parts.push(text.slice(at, start), <Text key={start} style={{ color }}>{text.slice(start, end)}</Text>);
    at = end;
  }
  return [...parts, text.slice(at)];
}

export function Demo({ theme }: { theme: MarkitTheme }) {
  const [length, grow] = useState(0);
  const [tapped, tap] = useState('');
  const scroller = useRef<ScrollView>(null);
  const [runs, colour] = useState<readonly number[]>([]);
  useEffect(() => void highlightMarkit(source, 'ts').then(colour, () => undefined), []);
  const stream = mixed(4);
  const done = length >= stream.length;
  useEffect(() => {
    if (done) return;
    const timer = setTimeout(() => grow(length + 12), 50);
    return () => clearTimeout(timer);
  }, [length, done]);
  const page = { backgroundColor: theme.dark ? '#0d1117' : '#fff' };
  const words = { color: theme.dark ? '#e6edf3' : '#24292f' };
  return (
    <ScrollView ref={scroller} style={page} contentContainerStyle={styles.page}>
      <Markit
        markdown={everything}
        theme={theme}
        flavor="agent"
        testID="everything"
        onLink={tap}
        onReference={({ kind, target }) => tap(`${kind} ${target}`)}
        onTask={task => tap(`task ${task.index} ${String(task.checked)}`)}
        renderSlot={({ kind, name }) => <View style={styles.slot}><Text style={words}>{kind}: {name}</Text></View>}
      />
      <Text style={words} testID="tapped">{tapped}</Text>
      <Text style={words} testID="source">{coloured(source, runs, theme.dark === true)}</Text>
      <View style={styles.bubble}><Markit markdown="A **short** note" theme={theme} hugs /></View>
      <Markit markdown={answers[2]!} theme={theme} flavor="agent" />
      <Markit markdown={stream.slice(0, length)} streaming={!done} theme={theme} flavor="agent" testID="stream" />
    </ScrollView>
  );
}

const styles = StyleSheet.create({
  page: { padding: 16, paddingTop: 60, gap: 24 },
  bubble: { alignSelf: 'flex-end', borderRadius: 14, paddingHorizontal: 14, paddingVertical: 8, backgroundColor: '#8884' },
  slot: { height: 90, alignItems: 'center', justifyContent: 'center', backgroundColor: '#8882' },
});
