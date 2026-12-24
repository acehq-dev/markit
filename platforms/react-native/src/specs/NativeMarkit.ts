import { TurboModuleRegistry, type CodegenTypes, type TurboModule } from 'react-native';

/** Every call but `highlight` returns something, so that it runs at once, on the calling thread. */
export interface Spec extends TurboModule {
  /** Adds text to a mounted answer. False when there is none of that name. */
  append(answer: CodegenTypes.Int32, markdown: string, finished: boolean): boolean;
  /** Gives an image or diagram this much height in the text. */
  makeRoom(answer: CodegenTypes.Int32, slot: string, height: CodegenTypes.Double): boolean;
  /** Keeps a theme for good and returns its number. */
  addTheme(json: string): CodegenTypes.Double;
  /** Lays an answer out in the background, for a view that will show the same text soon. */
  prepare(
    markdown: string,
    flavor: CodegenTypes.Int32,
    width: CodegenTypes.Double,
    theme: CodegenTypes.Int32,
    collapseAbove: CodegenTypes.Int32,
    visibleLines: CodegenTypes.Int32,
    tasks: boolean,
    draws: boolean,
  ): boolean;
  /** Coloured runs as a JSON list of start, end, light and dark colour, over and over. */
  highlight(source: string, language: string): Promise<string>;
}

export default TurboModuleRegistry.getEnforcing<Spec>('Markit');
