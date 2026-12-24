import { Markit, type MarkitTheme, type prepareMarkit } from '@markit/react-native';
import { useEffect, useRef } from 'react';
import { Dimensions, FlatList, StyleSheet, View } from 'react-native';
import { native, steady, wait } from './bench';
import { answers } from './texts';

/** A transcript that scrolls by a fifth of a screen a frame, as fast as a hard flick. */
export function Scrolling({ theme, prepare }: { theme: MarkitTheme; prepare?: typeof prepareMarkit }) {
  const list = useRef<FlatList<string>>(null);
  const { height, width } = Dimensions.get('window');
  if (prepare) for (const answer of answers.slice(0, 40)) prepare(answer, width - 32, { theme, flavor: 'agent' });
  useEffect(() => {
    void (async () => {
      await wait(2500);
      await steady(
        prepare ? 'scroll, prepared' : 'scroll', 120,
        async () => { list.current?.scrollToOffset({ offset: 0, animated: false }); },
        at => { list.current?.scrollToOffset({ offset: ((at + 1) * height) / 5, animated: false }); },
      );
      native.log('done');
    })();
  }, []);
  return (
    <FlatList
      ref={list}
      data={answers}
      keyExtractor={(_, index) => String(index)}
      renderItem={({ item }) => <View style={styles.row}><Markit markdown={item} theme={theme} flavor="agent" /></View>}
    />
  );
}

const styles = StyleSheet.create({ row: { paddingHorizontal: 16, paddingVertical: 12 } });
