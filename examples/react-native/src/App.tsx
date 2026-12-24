import { prepareMarkit, type MarkitTheme } from '@markit/react-native';
import { useColorScheme } from 'react-native';
import { Demo } from './Demo';
import { Scrolling } from './Scrolling';
import { Updates } from './Updates';

const light: MarkitTheme = {};
const dark: MarkitTheme = { dark: true };

export function App({ bench }: { bench?: string | null }) {
  const theme = useColorScheme() === 'dark' ? dark : light;
  // `updates` measures every shape of answer, `updates:code` one.
  if (bench?.startsWith('updates')) return <Updates theme={theme} only={bench.split(':')[1]} />;
  if (bench === 'scrolling') return <Scrolling theme={theme} />;
  if (bench === 'prepared') return <Scrolling theme={theme} prepare={prepareMarkit} />;
  return <Demo theme={theme} />;
}
