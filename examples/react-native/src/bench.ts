import { NativeModules } from 'react-native';

interface Native {
  cpu(): number;
  main(): { total: number; longest: number };
  log(line: string): boolean;
}
export const native = NativeModules.Bench as Native;

export const wait = (ms: number) => new Promise<void>(resolve => { setTimeout(resolve, ms); });

type Step = Readonly<{ script: number; markit: number; main: number; turn: number }>;

/** JavaScript from the start of a render to the end of its effects, added up until a step takes it. */
export const rendered = { time: 0 };

function report(name: string, values: readonly number[]): void {
  const sorted = [...values].sort((a, b) => a - b);
  const at = (part: number) => (sorted[Math.floor((sorted.length - 1) * part)] ?? NaN).toFixed(2).padStart(6);
  native.log(`${name.padEnd(40)} p50 ${at(0.5)}  p95 ${at(0.95)}  p99 ${at(0.99)}  max ${at(1)} ms  (${values.length})`);
}

const middle = (values: readonly number[]) => [...values].sort((a, b) => a - b)[Math.floor(values.length / 2)] ?? NaN;

/**
 * Takes the same steps several times over and reports each step's median. What
 * a step costs comes back every time; a pause caused by another program does not.
 */
export async function steady(
  name: string, count: number, prepare: () => Promise<void>, step: (at: number) => void, rounds = 5, pause = 32,
): Promise<void> {
  const all: Step[][] = [];
  for (let round = 0; round < rounds; round++) {
    await prepare();
    await wait(400);
    const steps: Step[] = [];
    native.main();
    for (let at = 0; at < count; at++) {
      rendered.time = 0;
      const start = native.cpu();
      step(at);
      await wait(pause);
      const script = native.cpu() - start;
      const { total, longest } = native.main();
      steps.push({ script, markit: rendered.time, main: total, turn: longest });
    }
    all.push(steps);
  }
  const steps = Array.from({ length: count }, (_, at) => at);
  const of = (key: keyof Step) => steps.map(at => middle(all.map(round => round[at]![key])));
  report(`${name}: JavaScript`, of('script'));
  if (all[0]!.some(step => step.markit > 0)) report(`${name}: JavaScript, <Markit> alone`, of('markit'));
  report(`${name}: main thread`, of('main'));
  report(`${name}: main thread, longest turn`, of('turn'));
}
