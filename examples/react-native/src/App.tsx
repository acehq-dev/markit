import { prepareMarkit, type MarkitTheme } from '@markit/react-native';
import { useColorScheme } from 'react-native';
import { Demo } from './Demo';
import { Scrolling } from './Scrolling';
import { Updates } from './Updates';

const light: MarkitTheme = {};
const dark: MarkitTheme = { dark: true };

export function App({ bench }: { bench?: string | null }) {
  const theme = useColorScheme() === 'dark' ? dark : light;
  if (bench === 'updates') return <Updates theme={theme} />;
  if (bench === 'scrolling') return <Scrolling theme={theme} />;
  if (bench === 'prepared') return <Scrolling theme={theme} prepare={prepareMarkit} />;
  return <Demo theme={theme} />;
}
