/** Real ScannerClient: async-spawns the Dart CLI (never blocks the extension host) and parses stderr progress. */
import { ChildProcess, spawn } from 'child_process';
import { readFileSync } from 'fs';
import * as path from 'path';
import {
  buildDoctorArgs, buildDupesArgs, buildExcludeArgs, buildExplainArgs, buildFixArgs, buildScanArgs, classifyExit,
  parseExcludeList, parseScanReport,
} from './cli';
import { actionableDartRunError, planSpawn, resolveRunCwd, validateScannerPath, wrapBatchLauncher } from './spawn-safety';
import { assertTrusted } from './trust';
import { ProgressLineBuffer } from '../progress/progress-events';
import { CliResolution } from '../cli/cli-discovery';
import { killTree, probeHelp } from '../cli/cli-node';
import { CliCapabilities, EXIT_BUSY, MAX_BUSY_ATTEMPTS, NO_CAPABILITIES, parseCapabilities, politeArgs, retryWhileBusy } from '../cli/policy';
import {
  CancelToken, FixOptions, FixResult, ProgressSink, ScanCancelledError, ScanOptions, ScanResult, ScannerClient,
} from './types';

export interface CliConfig {
  command: string; scannerPath: string; isTrusted?: () => boolean;
  /** Discovery result (bundled/PATH/download/setting); when absent or `dart-run`, `command` + `scannerPath` are used. */
  resolve?: () => Promise<CliResolution | undefined>;
  /** Polite mode (default true when omitted): low priority, auto jobs, wait on the CLI lock. */
  polite?: () => boolean;
  jobs?: () => number;
}
const LONG_RUNNING = new Set(['scan', 'dupes', 'fix']);
const sleep = (ms: number, token: CancelToken): Promise<void> => new Promise((r) => { const t = setTimeout(r, ms); token.onCancel(() => { clearTimeout(t); r(); }); });
interface RunOut { stdout: string; stderr: string; code: number; done?: Record<string, unknown> }

/** Returned by refreshCatalog when there is nothing to regenerate; the command shows it instead of claiming a refresh. */
export const CATALOG_BUILT_IN = 'The rule catalog is built into the scanner; new rules arrive with extension updates.';

/** CLI message when `catalog --refresh` finds no saropa_dart_utils source tree to derive the catalog from. */
const NO_LIBRARY_SOURCE = 'Cannot find the library lib/ directory';

/** Cap on retained stdout/stderr text so a huge report cannot exhaust extension-host memory. */
const MAX_CAPTURE = 256 * 1024 * 1024;

export class CliScannerClient implements ScannerClient {
  constructor(private readonly getConfig: () => CliConfig) {}

  private readonly live = new Set<ChildProcess>();
  private readonly caps = new Map<string, Promise<CliCapabilities>>();

  /** Kills every scanner process this client started (window close, extension deactivate). */
  dispose(): void { for (const c of this.live) { killTree(c); } this.live.clear(); }

  private capabilities(exe: string, lead: string[]): Promise<CliCapabilities> {
    const key = [exe, ...lead].join(' ');
    let p = this.caps.get(key);
    if (!p) { p = probeHelp(exe, lead).then((h) => (h ? parseCapabilities(h) : NO_CAPABILITIES)); this.caps.set(key, p); }
    return p;
  }

  private async plan(cfg: CliConfig, args: string[]): Promise<{ exe: string; args: string[]; cwd: string | undefined; verbatim?: boolean } | string> {
    const r = await cfg.resolve?.();
    if (r && r.source !== 'dart-run' && r.exe) {
      const polite = LONG_RUNNING.has(args[0]) && (cfg.polite?.() ?? true) ? politeArgs(await this.capabilities(r.exe, r.args), true, cfg.jobs?.() ?? 0) : [];
      return { exe: r.exe, args: [...r.args, ...args, ...polite], cwd: undefined };
    }
    const plan = planSpawn(cfg.command, args);
    if (!plan.ok) { return plan.error ?? 'invalid command'; }
    const pathError = validateScannerPath(cfg.scannerPath);
    if (pathError) { return pathError; }
    // A bare `dart` on Windows is dart.bat: use the launcher discovery resolved (dart.exe, or the .bat via a validated cmd.exe line).
    if (r?.source === 'dart-run' && r.exe && plan.exe === 'dart') {
      const w = wrapBatchLauncher(r.exe, plan.args);
      return w.ok ? { exe: w.exe, args: w.args, cwd: cfg.scannerPath, verbatim: w.verbatim } : (w.error ?? 'invalid command');
    }
    return { exe: plan.exe, args: plan.args, cwd: cfg.scannerPath, verbatim: plan.verbatim };
  }

  private async run(args: string[], root: string, token: CancelToken, onProgress?: ProgressSink): Promise<RunOut> {
    const cfg = this.getConfig();
    assertTrusted(cfg.isTrusted);
    const plan = await this.plan(cfg, args);
    if (typeof plan === 'string') { throw new Error(plan); }
    // dart-run fallback only (resolved binaries have cwd undefined): with no scannerPath, use <root>/tool/scanner when present,
    // because `dart run saropa_scan:saropa_scan` needs the package's own pubspec in cwd (bug: "Could not find package saropa_scan").
    // Reader returns undefined on any fs error so a missing/unreadable pubspec just means "no fallback".
    const readPubspec = (p: string): string | undefined => { try { return readFileSync(p, 'utf8'); } catch { return undefined; } };
    const cwd = resolveRunCwd(root, plan.cwd, readPubspec);
    const r = await retryWhileBusy<RunOut>({
      attempt: async () => { const o = await this.spawnOnce({ exe: plan.exe, args: plan.args, cwd, verbatim: plan.verbatim }, token, onProgress); return { code: o.code, value: o }; },
      sleep: (ms) => sleep(ms, token), cancelled: () => token.cancelled,
      onWait: () => onProgress?.({ event: 'lock', message: 'Another scan is already running (waiting...)' }),
    });
    if (token.cancelled) { throw new ScanCancelledError(); }
    if (r.gaveUp) { throw new Error(`Another scan was still running after ${MAX_BUSY_ATTEMPTS} checks; try again when it has finished.`); }
    return r.value;
  }

  private spawnOnce(cmd: { exe: string; args: string[]; cwd: string; verbatim?: boolean }, token: CancelToken, onProgress?: ProgressSink): Promise<RunOut> {
    const { exe, args, cwd, verbatim } = cmd;
    return new Promise((resolve, reject) => {
      // Never a shell: args stay an array so file names such as `a&calc.dart` are inert on every platform.
      // POSIX: own process group so the whole tree can be killed; the child never outlives its request (see dispose()).
      const child = spawn(exe, args, { cwd, shell: false, windowsHide: true, windowsVerbatimArguments: verbatim === true, detached: process.platform !== 'win32' });
      this.live.add(child);
      let stdout = ''; let stderr = ''; let done: Record<string, unknown> | undefined;
      const lines = new ProgressLineBuffer((e) => { if (e.event === 'done') { done = e.summary; } onProgress?.(e); }, (l) => { stderr += `${l}\n`; });
      child.stdout.on('data', (d: Buffer) => { if (stdout.length < MAX_CAPTURE) { stdout += d.toString(); } });
      child.stderr.on('data', (d: Buffer) => lines.push(d.toString()));
      token.onCancel(() => killTree(child));
      child.on('error', (e) => { this.live.delete(child); reject(e); });
      child.on('close', (code) => { this.live.delete(child); lines.end(); resolve({ stdout, stderr, code: code ?? 2, done }); });
    });
  }

  /** Exit 0/1 succeed (1 = findings), 130/143 are a cancel, anything else (2 = tool error) throws. */
  private check(r: RunOut, what: string): void {
    const kind = classifyExit(r.code);
    if (kind === 'cancelled') { throw new ScanCancelledError(); }
    if (kind === 'error') { throw new Error(`${what} failed: ${actionableDartRunError(r.stderr.trim()) || `exit code ${r.code}${r.code === EXIT_BUSY ? ' (another scan is running)' : ''}`}`); }
  }

  private async findings(args: string[], opts: ScanOptions, token: CancelToken, on?: ProgressSink): Promise<ScanResult> {
    const r = await this.run(args, opts.workspaceRoot, token, on);
    this.check(r, 'saropa_scan');
    const { findings, summary } = parseScanReport(r.stdout);
    const hidden = r.done?.hidden;
    return { findings, summary, exitCode: r.code, stderr: r.stderr, hidden: typeof hidden === 'number' ? hidden : 0 };
  }

  scan(opts: ScanOptions, token: CancelToken, on?: ProgressSink): Promise<ScanResult> {
    // `--files` is resolved against the CLI's cwd (not the root), so hand it an absolute path.
    const file = opts.file ? path.resolve(opts.workspaceRoot, opts.file) : undefined;
    return this.findings(buildScanArgs({ ...opts, file }), opts, token, on);
  }

  dupes(opts: ScanOptions, token: CancelToken, on?: ProgressSink): Promise<ScanResult> {
    return this.findings(buildDupesArgs(opts), opts, token, on);
  }

  async fix(opts: FixOptions, token: CancelToken, on?: ProgressSink): Promise<FixResult> {
    const r = await this.run(buildFixArgs(opts), opts.workspaceRoot, token, on);
    this.check(r, 'saropa_scan fix');
    return { exitCode: r.code, stdout: r.stdout, stderr: r.stderr, summary: r.done };
  }

  /** Run a text-producing command; any non-zero exit (other than the `okCodes`) rejects. */
  private async text(args: string[], root: string, token: CancelToken, okCodes: number[] = [0]): Promise<string> {
    const r = await this.run(args, root, token);
    if (classifyExit(r.code) === 'cancelled') { throw new ScanCancelledError(); }
    if (!okCodes.includes(r.code)) { throw new Error(r.stderr.trim() || r.stdout.trim() || `exit code ${r.code}`); }
    return r.stdout;
  }

  /**
   * `catalog --refresh` regenerates the catalog from a saropa_dart_utils source checkout. A compiled scanner (bundled, built
   * or downloaded) carries its catalog inside the executable and has no such checkout, so that one refusal is a normal state:
   * report the loaded catalog instead of failing. Every other error still rejects.
   */
  async refreshCatalog(root: string, token: CancelToken): Promise<string> {
    try {
      return await this.text(['catalog', '--refresh'], root, token);
    } catch (e) {
      if (!(e instanceof Error) || !e.message.includes(NO_LIBRARY_SOURCE)) { throw e; }
      return `${CATALOG_BUILT_IN}
${await this.text(['catalog'], root, token)}`;
    }
  }

  async excludeList(root: string, token: CancelToken): Promise<string[]> {
    return parseExcludeList(await this.text(buildExcludeArgs(root, 'list'), root, token));
  }

  async excludeAdd(root: string, glob: string, token: CancelToken): Promise<void> {
    await this.text(buildExcludeArgs(root, 'add', glob), root, token);
  }

  /** Exit 1 means the glob was not in the yaml: the desired state already holds, so it is not an error. */
  async excludeRemove(root: string, glob: string, token: CancelToken): Promise<void> {
    await this.text(buildExcludeArgs(root, 'remove', glob), root, token, [0, 1]);
  }

  /** `doctor` exits 1 when it finds blockers; the report is still valid JSON. */
  doctor(root: string, token: CancelToken): Promise<string> {
    return this.text(buildDoctorArgs(root), root, token, [0, 1]);
  }

  /** `explain <file>:<line>` exits 1 when the location is flagged (like scan), 2 for an unknown rule/location. */
  explain(root: string, target: string, token: CancelToken): Promise<string> {
    return this.text(buildExplainArgs(root, target), root, token, [0, 1]);
  }
}
