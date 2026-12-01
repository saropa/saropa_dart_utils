/**
 * Progress protocol (contract v2): the CLI writes one JSON object per line to stderr when run with
 * `--progress jsonl`. Pure TS, no vscode import, so it is unit-testable and reusable by every screen.
 */
export type ProgressEvent =
  | { event: 'start'; phases: string[]; files?: number }
  | { event: 'progress'; phase: string; done: number; total: number; file?: string;
      elapsedMs?: number; etaMs?: number; cached?: number }
  | { event: 'done'; summary: Record<string, unknown>; elapsedMs?: number }
  | { event: 'error'; message: string }
  /** Governor events (CLI single-flight lock / resource throttle); `message` is shown verbatim when present. */
  | { event: 'lock' | 'throttle'; message?: string; state?: string };

const num = (v: unknown): number | undefined => (typeof v === 'number' && Number.isFinite(v) && v >= 0 ? v : undefined);

/** Parse one stderr line; returns undefined for noise, malformed JSON, or unknown events. */
export function parseProgressLine(line: string): ProgressEvent | undefined {
  const t = line.trim();
  if (!t.startsWith('{')) { return undefined; }
  let o: Record<string, unknown>;
  try { o = JSON.parse(t) as Record<string, unknown>; } catch { return undefined; }
  if (!o || typeof o !== 'object') { return undefined; }
  switch (o.event) {
    case 'start':
      return { event: 'start',
        phases: Array.isArray(o.phases) ? o.phases.filter((p): p is string => typeof p === 'string') : [],
        files: num(o.files) };
    case 'progress':
      if (typeof o.phase !== 'string') { return undefined; }
      return { event: 'progress', phase: o.phase, done: num(o.done) ?? 0, total: num(o.total) ?? 0,
        file: typeof o.file === 'string' ? o.file : undefined,
        elapsedMs: num(o.elapsedMs), etaMs: num(o.etaMs), cached: num(o.cached) };
    case 'done':
      return { event: 'done', summary: (o.summary && typeof o.summary === 'object' ? o.summary : {}) as Record<string, unknown>,
        elapsedMs: num(o.elapsedMs) };
    case 'error':
      return { event: 'error', message: typeof o.message === 'string' ? o.message : 'unknown error' };
    case 'lock': case 'throttle':
      return { event: o.event, message: typeof o.message === 'string' ? o.message : undefined, state: typeof o.state === 'string' ? o.state : typeof o.status === 'string' ? o.status : undefined };
    default:
      return undefined;
  }
}

/** Accumulates stderr chunks and emits an event per complete line (chunks may split lines). */
export class ProgressLineBuffer {
  private rest = '';
  constructor(private readonly onEvent: (e: ProgressEvent) => void,
    private readonly onNoise?: (line: string) => void) {}

  push(chunk: string): void {
    this.rest += chunk;
    const lines = this.rest.split(/\r?\n/);
    this.rest = lines.pop() ?? '';
    for (const l of lines) { this.emit(l); }
  }

  /** Flush a trailing line that had no newline. */
  end(): void {
    if (this.rest) { this.emit(this.rest); }
    this.rest = '';
  }

  private emit(line: string): void {
    if (!line.trim()) { return; }
    const e = parseProgressLine(line);
    if (e) { this.onEvent(e); } else { this.onNoise?.(line); }
  }
}
