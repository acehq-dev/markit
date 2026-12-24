import { memo, useCallback, useEffect, useMemo, useRef, useState, type ReactNode } from 'react';
import { StyleSheet, useWindowDimensions, View, type LayoutChangeEvent, type StyleProp, type ViewStyle } from 'react-native';
import { continues, give, keeps, send } from './answer';
import MarkitAnswer, { type NativeProps } from './specs/MarkitAnswerNativeComponent';
import NativeMarkit from './specs/NativeMarkit';
import { themeNumber, type MarkitTheme } from './theme';

export type MarkitFlavor = 'standard' | 'github' | 'agent';
export type MarkitCodeCollapse = Readonly<{ above: number; visibleLines: number }>;
export type MarkitReference = Readonly<{ kind: string; target: string }>;
/** A task box the reader tapped: tick or clear `source[offset]` and render again. */
export type MarkitTask = Readonly<{ index: number; offset: number; checked: boolean }>;
/** Room for an image (`name` is its URL, `source` its alternative text) or a diagram (`name` is its language). */
export type MarkitSlot = Readonly<{ kind: 'image' | 'diagram'; name: string; source: string; width: number }>;

export interface MarkitLayout {
  theme?: MarkitTheme | undefined;
  /** The dialect: `agent` for coding agents' answers, `github` for pull requests, issues and comments. */
  flavor?: MarkitFlavor | undefined;
  /** When a long code block shows only its first lines. Leave out to never fold. */
  collapseCode?: MarkitCodeCollapse | undefined;
}

export interface MarkitProps extends MarkitLayout {
  /** The whole Markdown so far. Text that only grows is sent and laid out piece by piece. */
  markdown: string;
  /** More text will come. */
  streaming?: boolean | undefined;
  /**
   * Text that grows between renders, so a streamed piece costs React nothing. While `streaming`, this is
   * called with a function to give the whole text so far to: at once, and whenever there is more. It
   * returns how to stop. A new function starts over, so keep it the same.
   */
  follow?: ((show: (markdown: string) => void) => () => void) | undefined;
  selectable?: boolean | undefined;
  /** As narrow as the text, for a chat bubble. */
  hugs?: boolean | undefined;
  style?: StyleProp<ViewStyle> | undefined;
  onLayout?: ((event: LayoutChangeEvent) => void) | undefined;
  testID?: string | undefined;
  onLink?: ((url: string) => void) | undefined;
  onReference?: ((reference: MarkitReference) => void) | undefined;
  /** Task boxes can be tapped only while this is set. */
  onTask?: ((task: MarkitTask) => void) | undefined;
  onError?: ((message: string) => void) | undefined;
  /** Draws an image or a finished diagram. The text makes room for the height it takes; null leaves the text as it is. */
  renderSlot?: ((slot: MarkitSlot) => ReactNode) | undefined;
}

const flavors: Record<MarkitFlavor, number> = { standard: 0, github: 1, agent: 2 };

type Handlers = Pick<MarkitProps, 'onLink' | 'onReference' | 'onTask' | 'onError'>;
type Slots = Parameters<NonNullable<NativeProps['onSlots']>>[0]['nativeEvent']['slots'];

export const Markit = memo(function Markit({
  markdown, streaming = false, follow, theme, flavor = 'standard', collapseCode, selectable = true, hugs = false, style, onLayout, testID,
  onLink, onReference, onTask, onError, renderSlot,
}: MarkitProps): ReactNode {
  const [mounted, mount] = useState(() => give(markdown, !streaming));
  let given = mounted;
  if (!keeps(mounted, markdown, streaming && follow !== undefined)) {
    given = give(markdown, !streaming);
    mount(given);
  }
  // Not layout effects: React Native commits the whole screen again for each of those.
  const current = useRef(given);
  useEffect(() => {
    current.current = given;
    given.asked = markdown;
    send(given, markdown, !streaming, NativeMarkit.append);
  }, [given, markdown, streaming]);
  useEffect(() => (streaming ? follow?.(text => {
    if (continues(current.current, text)) send(current.current, text, false, NativeMarkit.append);
    else mount(give(text, false, current.current.asked));
  }) : undefined), [follow, streaming]);

  // Handlers are read when something happens, so new ones never touch the native view.
  const handlers = useRef<Handlers>({});
  useEffect(() => { handlers.current = { onLink, onReference, onTask, onError }; }, [onLink, onReference, onTask, onError]);

  const [placed, place] = useState<{ name: number; slots: Slots } | null>(null);
  const number = themeNumber(theme);
  const { fontScale } = useWindowDimensions();
  const above = collapseCode?.above ?? 0;
  const visibleLines = collapseCode?.visibleLines ?? 0;
  const tasks = onTask !== undefined;
  const draws = renderSlot !== undefined;
  // The same element while text streams, so React leaves the native view alone.
  const text = useMemo(() => (
    <MarkitAnswer
      key={given.name}
      answer={given.name}
      markdown={given.markdown}
      finished={given.finished}
      flavor={flavors[flavor]}
      theme={number}
      textScale={fontScale}
      collapseAbove={above}
      visibleLines={visibleLines}
      hugs={hugs}
      selectable={selectable}
      tasks={tasks}
      draws={draws}
      onLink={({ nativeEvent }) => handlers.current.onLink?.(nativeEvent.url)}
      onReference={({ nativeEvent: { kind, target } }) => handlers.current.onReference?.({ kind, target })}
      onTask={({ nativeEvent: { index, offset, checked } }) => handlers.current.onTask?.({ index, offset, checked })}
      onFailure={({ nativeEvent }) => handlers.current.onError?.(nativeEvent.message)}
      onSlots={({ nativeEvent }) => place({ name: given.name, slots: nativeEvent.slots })}
    />
  ), [given, flavor, number, fontScale, above, visibleLines, hugs, selectable, tasks, draws]);

  const slots = renderSlot && placed?.name === given.name ? placed.slots : [];
  return (
    <View style={hugs ? [styles.hugs, style] : style} onLayout={onLayout} testID={testID}>
      {text}
      {slots.map(slot => <Slot key={slot.key} answer={given.name} slot={slot} render={renderSlot!} />)}
    </View>
  );
});

function Slot({ answer, slot, render }: { answer: number; slot: Slots[number]; render: (slot: MarkitSlot) => ReactNode }): ReactNode {
  const { key, kind, name, source, left, top, width, height } = slot;
  const measure = useCallback((event: LayoutChangeEvent) => {
    NativeMarkit.makeRoom(answer, key, event.nativeEvent.layout.height);
  }, [answer, key]);
  const drawn = useMemo(
    () => render({ kind: kind === 'image' ? 'image' : 'diagram', name, source, width }),
    [render, kind, name, source, width],
  );
  // Until the text has made room, this would lie over the words below.
  return <View style={[styles.slot, { left, top, width, opacity: height > 0 ? 1 : 0 }]} onLayout={measure}>{drawn}</View>;
}

const styles = StyleSheet.create({
  hugs: { alignSelf: 'flex-start' },
  slot: { position: 'absolute' },
});

/**
 * Lays a finished answer out in the background, for a `<Markit>` of this
 * width (in points) that is about to show it. Mounting it then costs nothing
 * but the views.
 */
export function prepareMarkit(
  markdown: string,
  width: number,
  { theme, flavor = 'standard', collapseCode, tasks = false, slots = false }: MarkitLayout & { tasks?: boolean | undefined; slots?: boolean | undefined } = {},
): void {
  NativeMarkit.prepare(
    markdown, flavors[flavor], width, themeNumber(theme), collapseCode?.above ?? 0, collapseCode?.visibleLines ?? 0, tasks, slots,
  );
}
