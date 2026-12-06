// Type definitions for Motolii expression & Vism host globals
// (host_prelude.js in expressions; panel_script.cpp in Vism panels & cards).

export type Vec2 = [number, number];
export type Vec3 = [number, number, number];
export type Vec4 = [number, number, number, number];

export interface LayerBounds {
  readonly x: number;
  readonly y: number;
  readonly width: number;
  readonly height: number;
  readonly left: number;
  readonly top: number;
  readonly rotate: number;
  readonly halfX: number;
  readonly halfY: number;
  readonly px: number;
}

export interface CameraInfo {
  readonly eye: Vec3;
  readonly look: Vec3;
  readonly up: Vec3;
  readonly fov: number;
  readonly distance: number;
  readonly id: number;
}

export interface AudioBands {
  readonly bass: number;
  readonly lowMid: number;
  readonly highMid: number;
  readonly treble: number;
  readonly rms: number;
}

export interface LipSyncState {
  readonly open: number;
  readonly a: number;
  readonly i: number;
  readonly u: number;
  readonly e: number;
  readonly o: number;
  readonly energy: number;
}

export interface SpeechWord {
  readonly text: string;
  readonly start: number;
  readonly end: number;
  readonly confidence: number;
}

export interface DataTable<T = Record<string, string | number | boolean | null>> {
  readonly file: string;
  readonly index: number;
  readonly count: number;
  readonly headers: string[];
  readonly rows: T[];
  readonly row: T | null;
  readonly raw?: unknown;
}

export interface OscHost {
  readonly port: number;
  get(address: string, fallback?: number): number;
  vec(address: string): number[];
  text(address: string): string;
  keys(): string[];
}

export interface AudioHandle extends AudioBands {
  at(t: number): AudioHandle;
  bands(t?: number): AudioBands;
  spectrum(out?: Uint8Array | Float32Array, t?: number): Uint8Array | Float32Array;
  wave(out?: Float32Array, t?: number): Float32Array;
  waveLeft(out?: Float32Array, t?: number): Float32Array;
  waveRight(out?: Float32Array, t?: number): Float32Array;
  lipSync(t?: number): LipSyncState;
  /** Vism UI runtime extras (populated from ctx.waveform / ctx.strikes when present). */
  readonly waveform?: number[];
  readonly strikes?: number[];
}

export interface MidiState {
  readonly vel: number;
  readonly velocity?: number;
  readonly pitch: number;
  readonly gate: number;
  readonly bpm?: number;
  readonly bend: number;
  readonly notes: Array<{ pitch: number; vel: number }>;
  cc(controller: number, t?: number): number;
}

export interface DetectResult {
  readonly width: number;
  readonly height: number;
  readonly points: Array<{ x: number; y: number; px: number; py: number; confidence: number; name: string }>;
  readonly boxes: Array<{ x: number; y: number; w: number; h: number; cx: number; cy: number; confidence: number; text: string }>;
}

export interface TrackResult {
  readonly dx: number;
  readonly dy: number;
  readonly scale: number;
  readonly rotation: number;
  readonly confidence: number;
  readonly matches: number;
}

export interface TraceContoursResult {
  readonly contours: Array<Array<Vec2>>;
  readonly svgPath: string;
}

export interface LayerHandle {
  readonly id: number;
  readonly exists: boolean;
  readonly name: string;
  readonly kind: string;
  readonly text: string;
  readonly textStyles: string;
  readonly index: number;
  readonly parent: LayerHandle | null;
  readonly children: LayerHandle[];
  readonly start: number;
  readonly duration: number;
  readonly x: number;
  readonly y: number;
  readonly z: number;
  readonly pos: Vec3;
  readonly size: number;
  readonly scaleX: number;
  readonly scaleY: number;
  readonly scaleZ: number;
  readonly scale: Vec3;
  readonly anchor: Vec3;
  readonly rotate: number;
  readonly rotateX: number;
  readonly rotateY: number;
  readonly opacity: number;
  readonly bounds: LayerBounds | null;
  /** Vism UI runtime metadata (when backed by ctx.layers). */
  readonly visible?: boolean;
  readonly selected?: boolean;
  readonly fill?: string;

  at(t: number): LayerHandle;
  copy(index: number): LayerHandle;
  get(prop: string, fallback?: number, t?: number): number;
  word(prop: string): string;
  keys(prop: string): number[];
  fx(effectName: string, paramName: string, fallback?: number, t?: number): number;
  toWorld(point: Vec2 | Vec3, t?: number): Vec3;
  fromWorld(point: Vec2 | Vec3, t?: number): Vec2;
  sample(point: Vec2, radius?: Vec2 | number, postEffect?: boolean, t?: number): Vec4;
  detect(task?: 'face' | 'hand' | 'body' | 'saliency' | 'text' | string, t?: number): DetectResult;
  pathPoints(count?: number, offset?: number, t?: number): Array<{ x: number; y: number; z: number; angle: number }>;
  pointOnPath(u: number, t?: number): Vec3;
  tangentOnPath(u: number, t?: number): Vec2;
  distanceToPath(point: Vec2, t?: number): { distance: number; inside: boolean };
  gltfNodes(): string[];
  track(t?: number, refTime?: number): TrackResult;
  traceContours(threshold?: number, epsilon?: number, t?: number): TraceContoursResult;
  motionFlow(cols?: number, rows?: number, t?: number): Array<Vec2>;
  transcribe(locale?: string): SpeechWord[];
  lipSync(t?: number): LipSyncState;
  data<T = Record<string, string | number | boolean | null>>(file?: string, row?: number, t?: number): DataTable<T>;
}

export interface StageHost {
  readonly time: number;
  readonly fps: number;
  readonly frame: number;
  readonly width: number;
  readonly height: number;
  readonly duration: number;
  readonly px: number;
  readonly bpm: number;
  readonly bpmFrom: number;
  readonly beat: number;
  readonly layers: LayerHandle[];
  readonly self: LayerHandle;
  /** Selected layers in Vism UI panels (empty in expressions). */
  readonly selected?: LayerHandle[];
  readonly marks?: Array<{ time: number; name: string }>;

  camera(t?: number): CameraInfo;
  toScreen(point: Vec3, t?: number): Vec2;
  get(prop: string, fallback?: number, t?: number): number;
  word(prop: string): string;
  data<T = Record<string, string | number | boolean | null>>(file?: string, row?: number, t?: number): DataTable<T>;
}

export type TextStyleTarget = RegExp | string | [number, number];

export interface TextStyleProps {
  size?: number | string;
  color?: string;
  font?: string;
  tracking?: number | string;
  baseline?: number | string;
  [cssProperty: string]: number | string | undefined;
}

export type TextStylesValue =
  | string
  | Array<string | { target: TextStyleTarget; props?: TextStyleProps | string; [cssProperty: string]: unknown }>
  | Record<string, TextStyleProps | string>;

declare global {
  function layer(ref?: string | number | LayerHandle, t?: number): LayerHandle;
  function styleRule(target: TextStyleTarget, props: TextStyleProps | string): string;
  var textStyles:
    | ((t: number, k: Record<string, number | string>, value: string) => TextStylesValue)
    | undefined;
  const stage: StageHost;
  const audio: AudioHandle & ((ref?: string | number | LayerHandle, t?: number) => AudioHandle);
  const midi: MidiState & {
    (source?: string | number, channel?: number, t?: number): MidiState;
    live(channel?: number): MidiState;
  };
  const osc: OscHost;
}
