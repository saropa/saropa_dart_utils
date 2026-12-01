/** Pure progress state reducer and formatters shared by the notification and the status bar item. */
import { ProgressEvent } from './progress-events';
import { ScanAction } from '../core/types';

export interface ProgressState {
  running: boolean;
  action?: ScanAction;
  phases: string[];
  phase: string;
  done: number;
  total: number;
  file: string;
  elapsedMs: number;
  etaMs?: number;
  cached: number;
  error?: string;
  summary?: Record<string, unknown>;
  cancelled: boolean;
  /** Transient notice such as "Another scan is already running (waiting...)". */
  note?: string;
}

export const idleState = (): ProgressState => ({
  running: false, phases: [], phase: '', done: 0, total: 0, file: '', elapsedMs: 0, cached: 0, cancelled: false,
});

export function beginState(action: ScanAction): ProgressState {
  return { ...idleState(), running: true, action, phase: 'starting' };
}

export function reduceProgress(s: ProgressState, e: ProgressEvent): ProgressState {
  switch (e.event) {
    case 'start':
      return { ...s, phases: e.phases, phase: e.phases[0] ?? s.phase, total: e.files ?? s.total };
    case 'progress':
      return { ...s, note: undefined, phase: e.phase, done: e.done, total: e.total, file: e.file ?? s.file,
        elapsedMs: e.elapsedMs ?? s.elapsedMs, etaMs: e.etaMs, cached: e.cached ?? s.cached };
    case 'done':
      return { ...s, running: false, summary: e.summary, elapsedMs: e.elapsedMs ?? s.elapsedMs,
        done: s.total, etaMs: 0, phase: 'done' };
    case 'error':
      return { ...s, running: false, error: e.message };
    case 'lock':
      return { ...s, note: e.message ?? (e.state === 'acquired' ? undefined : 'Another scan is already running (waiting...)') };
    case 'throttle':
      return { ...s, note: e.message ?? (e.state === 'resumed' ? undefined : 'Throttled: the machine is busy') };
  }
}

/** 0..100, or undefined while the total is unknown. */
export function percent(s: Pick<ProgressState, 'done' | 'total'>): number | undefined {
  if (s.total <= 0) { return undefined; }
  return Math.min(100, Math.round((s.done / s.total) * 100));
}

export function formatDuration(ms: number | undefined): string {
  if (ms === undefined || !Number.isFinite(ms)) { return '--'; }
  const sec = Math.max(0, Math.round(ms / 1000));
  if (sec < 60) { return `${sec}s`; }
  const m = Math.floor(sec / 60);
  return m < 60 ? `${m}m ${sec % 60}s` : `${Math.floor(m / 60)}h ${m % 60}m`;
}

/** One-line description used by the notification message and status bar tooltip. */
export function describeProgress(s: ProgressState): string {
  const p = percent(s);
  const count = s.total > 0 ? `${s.done}/${s.total}` : `${s.done}`;
  const eta = s.etaMs !== undefined ? ` - ETA ${formatDuration(s.etaMs)}` : '';
  return `${s.note ? `${s.note} - ` : ''}${s.phase} ${count}${p === undefined ? '' : ` (${p}%)`}${eta}`;
}

/** Increment (percentage points) to report to withProgress since the previous reported percent. */
export function progressIncrement(prev: number, s: Pick<ProgressState, 'done' | 'total'>): number {
  const p = percent(s);
  return p === undefined ? 0 : Math.max(0, p - prev);
}
