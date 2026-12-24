import NativeMarkit from './specs/NativeMarkit';

/**
 * Colours source code in the background, for a view that draws it by itself.
 * Every coloured run is four numbers in a row: where it starts and ends in the
 * source, and its `0xrrggbb` in light and in dark. Text between runs is plain.
 */
export async function highlightMarkit(source: string, language: string): Promise<readonly number[]> {
  return JSON.parse(await NativeMarkit.highlight(source, language)) as number[];
}
