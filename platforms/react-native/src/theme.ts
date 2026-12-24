import { processColor, type ColorValue } from 'react-native';
import NativeMarkit from './specs/NativeMarkit';

/** One family for every weight, or the family that draws each weight. */
export type MarkitFontFamily = string | Readonly<Record<number, string>>;

export interface MarkitColors {
  text?: ColorValue | undefined;
  /** Quotes, code titles and controls. */
  secondaryText?: ColorValue | undefined;
  link?: ColorValue | undefined;
  inlineCodeBackground?: ColorValue | undefined;
  codeBackground?: ColorValue | undefined;
  codeHeaderBackground?: ColorValue | undefined;
  codeBorder?: ColorValue | undefined;
  quoteBar?: ColorValue | undefined;
  tableBorder?: ColorValue | undefined;
  tableHeaderBackground?: ColorValue | undefined;
  rule?: ColorValue | undefined;
  diffAddition?: ColorValue | undefined;
  diffDeletion?: ColorValue | undefined;
  alertNote?: ColorValue | undefined;
  alertTip?: ColorValue | undefined;
  alertImportant?: ColorValue | undefined;
  alertWarning?: ColorValue | undefined;
  alertCaution?: ColorValue | undefined;
}

/** Text sizes follow the reader's text size setting; lengths are in points. */
export interface MarkitMetrics {
  textSize?: number | undefined;
  /** Heading levels 1 to 6. */
  headingSizes?: readonly number[] | undefined;
  headingWeight?: number | undefined;
  codeSize?: number | undefined;
  tableSize?: number | undefined;
  tableMono?: boolean | undefined;
  captionSize?: number | undefined;
  footnoteSize?: number | undefined;
  lineSpacing?: number | undefined;
  codeLineSpacing?: number | undefined;
  paragraphSpacing?: number | undefined;
  blockSpacing?: number | undefined;
  listIndent?: number | undefined;
  listMarkerWidth?: number | undefined;
  quoteIndent?: number | undefined;
  quoteBarWidth?: number | undefined;
  borderWidth?: number | undefined;
  codeInsetTop?: number | undefined;
  codeInsetSide?: number | undefined;
  codeInsetBottom?: number | undefined;
  codeCornerRadius?: number | undefined;
  codeHeaderHeight?: number | undefined;
  inlineCodeRadius?: number | undefined;
  tableInsetVertical?: number | undefined;
  tableInsetSide?: number | undefined;
  tableColumns?: 'natural' | 'fitted' | undefined;
  tableMaxColumnWidth?: number | undefined;
  maxFormulaWidth?: number | undefined;
}

/** What a theme leaves out comes from the plain light or dark one. Keep one object per appearance. */
export interface MarkitTheme extends MarkitMetrics {
  dark?: boolean | undefined;
  colors?: MarkitColors | undefined;
  /** Replaces the renderer's eight syntax colours. Left out, plain code has the text's colour. */
  syntax?: readonly ColorValue[] | undefined;
  fonts?: Readonly<{ text?: MarkitFontFamily | undefined; mono?: MarkitFontFamily | undefined }> | undefined;
}

function ink(color: ColorValue): number {
  const value = processColor(color);
  if (typeof value !== 'number') throw new TypeError(`markit: a theme needs plain colours, not ${String(color)}`);
  return value;
}

function family(font: MarkitFontFamily | undefined): Readonly<Record<number, string>> | undefined {
  return typeof font === 'string' ? { 400: font } : font;
}

export function themeJson({ colors, syntax, fonts, ...metrics }: MarkitTheme): string {
  const inks = Object.entries(colors ?? {}).filter((entry): entry is [string, ColorValue] => entry[1] != null);
  return JSON.stringify({
    ...metrics,
    ...Object.fromEntries(inks.map(([name, color]) => [name, ink(color)])),
    ...(syntax && { syntax: syntax.map(ink) }),
    ...(fonts && { fonts: { text: family(fonts.text), mono: family(fonts.mono) } }),
  });
}

const numbers = new WeakMap<MarkitTheme, number>();

/** The native side keeps themes; views only name one, so a theme crosses once. */
export function themeNumber(theme: MarkitTheme | undefined): number {
  if (!theme) return 0;
  const known = numbers.get(theme);
  if (known !== undefined) return known;
  const number = NativeMarkit.addTheme(themeJson(theme));
  numbers.set(theme, number);
  return number;
}
