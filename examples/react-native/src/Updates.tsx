import { Markit, type MarkitTheme } from '@markit/react-native';
import { useEffect, useLayoutEffect, useRef, useState } from 'react';
import { ScrollView, StyleSheet } from 'react-native';
import { native, rendered, steady, wait } from './bench';
import { shapes } from './texts';

type Shown = Readonly<{ round: number; text: string; done: boolean }>;

let show: (shown: Shown) => void = () => {};

/** One row of a chat, the only thing that renders while its answer grows. */
function Row({ theme }: { theme: MarkitTheme }) {
  const [shown, set] = useState<Shown>({ round: 0, text: '', done: false });
  show = set;
  const start = native.cpu();
  useLayoutEffect(() => { rendered.time += native.cpu() - start; });
  return <Markit key={shown.round} markdown={shown.text} streaming={!shown.done} theme={theme} flavor="agent" />;
}

/** An answer that streams at the end of a chat, which follows it. */
export function Updates({ theme, only }: { theme: MarkitTheme; only?: string | undefined }) {
  const scroller = useRef<ScrollView>(null);
  useEffect(() => {
    void (async () => {
      await wait(1500);
      let round = 0;
      await steady('nothing', 100, async () => {}, () => {}, 3);
      for (const [name, steps] of Object.entries(shapes)) {
        if (only && only !== name) continue;
        const texts: string[] = [];
        for (const step of steps) texts.push((texts.at(-1) ?? '') + step);
        await steady(
          name, texts.length,
          async () => { round += 1; show({ round, text: '', done: false }); },
          at => show({ round, text: texts[at]!, done: at === texts.length - 1 }),
        );
      }
      native.log('done');
    })();
  }, [only]);
  return (
    <ScrollView ref={scroller} contentContainerStyle={styles.page} onContentSizeChange={() => scroller.current?.scrollToEnd({ animated: false })}>
      <Row theme={theme} />
    </ScrollView>
  );
}

const styles = StyleSheet.create({ page: { padding: 16, paddingTop: 60 } });
