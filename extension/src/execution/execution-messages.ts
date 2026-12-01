/** Execution screen message protocol and pure handler. */
import { ScanAction } from '../core/types';
import { ProgressState } from '../progress/progress-state';

export type ExecutionIn = { type: 'ready' } | { type: 'start'; action: ScanAction } | { type: 'cancel' };
export type ExecutionOut =
  | { type: 'state'; progress: ProgressState; findings: number; safety: string; command: string; trusted: boolean }
  | { type: 'notice'; level: 'info' | 'warn' | 'error'; text: string };

export interface ExecutionDeps {
  progress(): ProgressState;
  findings(): number;
  safety(): string;
  /** Exact command line that will be spawned (optional so tests can omit it). */
  command?(): string;
  trusted?(): boolean;
  start(action: ScanAction): void;
  cancel(): void;
}

const ACTIONS: readonly string[] = ['scan', 'fix', 'dupes'];

export function parseExecutionMessage(m: unknown): ExecutionIn | undefined {
  if (!m || typeof m !== 'object') { return undefined; }
  const o = m as Record<string, unknown>;
  if (o.type === 'ready' || o.type === 'cancel') { return { type: o.type }; }
  if (o.type === 'start' && typeof o.action === 'string' && ACTIONS.includes(o.action)) {
    return { type: 'start', action: o.action as ScanAction };
  }
  return undefined;
}

export function executionState(d: ExecutionDeps): ExecutionOut {
  return { type: 'state', progress: d.progress(), findings: d.findings(), safety: d.safety(), command: d.command?.() ?? '', trusted: d.trusted?.() ?? true };
}

export function handleExecutionMessage(raw: unknown, d: ExecutionDeps, post: (m: ExecutionOut) => void): void {
  const msg = parseExecutionMessage(raw);
  if (!msg) { post({ type: 'notice', level: 'error', text: 'Ignored malformed message.' }); return; }
  if (msg.type === 'start') { d.start(msg.action); }
  else if (msg.type === 'cancel') { d.cancel(); }
  post(executionState(d));
}
