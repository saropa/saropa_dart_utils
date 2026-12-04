/** One scanner process from start to exit: no shell, bounded capture, progress lines, and a cancel that kills the whole tree. */
import { ChildProcess, spawn } from 'child_process';
import { killTree } from '../cli/cli-node';
import { ProgressLineBuffer } from '../progress/progress-events';
import { CancelToken, ProgressSink } from './types';

/** What a finished run left behind; `done` is the summary of the final progress event, when one was sent. */
export interface RunOut { stdout: string; stderr: string; code: number; done?: Record<string, unknown> }

/** `verbatim` is set for the validated cmd.exe line that wraps a Windows batch launcher. */
export interface SpawnCommand { exe: string; args: string[]; cwd: string; verbatim?: boolean }

/** How the caller follows a run: the token that stops it and the sink for its progress. */
export interface RunWatch { token: CancelToken; onProgress?: ProgressSink }

/** Cap on retained stdout/stderr text so a huge report cannot exhaust extension-host memory. */
const MAX_CAPTURE = 256 * 1024 * 1024;

/** Collects a child's output: stdout as text, stderr split into progress events and plain lines. */
function capture(child: ChildProcess, onProgress?: ProgressSink): (code: number | null) => RunOut {
  let stdout = ''; let stderr = ''; let done: Record<string, unknown> | undefined;
  const lines = new ProgressLineBuffer((e) => { if (e.event === 'done') { done = e.summary; } onProgress?.(e); }, (l) => { stderr += `${l}\n`; });
  // The streams decode, not each chunk: a pipe may split a multi-byte character, and decoding the halves apart corrupts it
  // (a non-ASCII file name in the report, say).
  child.stdout?.setEncoding('utf8').on('data', (d: string) => { if (stdout.length < MAX_CAPTURE) { stdout += d; } });
  child.stderr?.setEncoding('utf8').on('data', (d: string) => lines.push(d));
  // Called once on close: flushes a last unterminated line first. A missing exit code means the tool died, hence 2.
  return (code) => { lines.end(); return { stdout, stderr, code: code ?? 2, done }; };
}

/** `live` holds the running children so the owner can kill them all on shutdown. */
export function spawnScanner(live: Set<ChildProcess>, cmd: SpawnCommand, watch: RunWatch): Promise<RunOut> {
  return new Promise((resolve, reject) => {
    // Never a shell: args stay an array so file names such as `a&calc.dart` are inert on every platform.
    // POSIX: own process group so the whole tree can be killed; the child never outlives its request.
    const child = spawn(cmd.exe, cmd.args, { cwd: cmd.cwd, shell: false, windowsHide: true, windowsVerbatimArguments: cmd.verbatim === true, detached: process.platform !== 'win32' });
    live.add(child);
    const finish = capture(child, watch.onProgress);
    watch.token.onCancel(() => killTree(child));
    child.on('error', (e) => { live.delete(child); reject(e); });
    child.on('close', (code) => { live.delete(child); resolve(finish(code)); });
  });
}
