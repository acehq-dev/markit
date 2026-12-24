import { codegenNativeComponent, type CodegenTypes, type HostComponent, type ViewProps } from 'react-native';

type LinkEvent = Readonly<{ url: string }>;
type ReferenceEvent = Readonly<{ kind: string; target: string }>;
type TaskEvent = Readonly<{ index: CodegenTypes.Int32; offset: CodegenTypes.Int32; checked: boolean }>;
type FailureEvent = Readonly<{ message: string }>;
type SlotsEvent = Readonly<{
  slots: {
    key: string;
    kind: string;
    name: string;
    source: string;
    left: CodegenTypes.Double;
    top: CodegenTypes.Double;
    width: CodegenTypes.Double;
    height: CodegenTypes.Double;
  }[];
}>;

export interface NativeProps extends ViewProps {
  /** Names the native answer in calls to the module. Never reused. */
  answer: CodegenTypes.Int32;
  /** The text the answer starts with. Later text goes through the module. */
  markdown: string;
  finished: boolean;
  flavor: CodegenTypes.Int32;
  theme: CodegenTypes.Int32;
  /** The reader's text size. The native side knows it too; a new one here asks for a new layout. */
  textScale: CodegenTypes.Float;
  collapseAbove: CodegenTypes.Int32;
  visibleLines: CodegenTypes.Int32;
  hugs: boolean;
  selectable: boolean;
  tasks: boolean;
  draws: boolean;
  onLink?: CodegenTypes.DirectEventHandler<LinkEvent>;
  onReference?: CodegenTypes.DirectEventHandler<ReferenceEvent>;
  onTask?: CodegenTypes.DirectEventHandler<TaskEvent>;
  onSlots?: CodegenTypes.DirectEventHandler<SlotsEvent>;
  onFailure?: CodegenTypes.DirectEventHandler<FailureEvent>;
}

// The size comes from the native layout, so its shadow node is written by hand in cpp/.
export default codegenNativeComponent<NativeProps>('MarkitAnswer', { interfaceOnly: true }) as HostComponent<NativeProps>;
