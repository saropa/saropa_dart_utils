/** Real ScannerClient: async-spawns the Dart CLI (never blocks the extension host) and parses stderr progress. */
import { spawn } from 'child_process';
import * as path from 'path';
import {
  buildDoctorArgs, buildDupesArgs, buildExcludeArgs, buildExplainArgs, buildFixArgs, buildScanArgs, classifyExit,
  parseExcludeList, parseScanReport,
} from './cli';
import { planSpawn, validateScannerPath } from './spawn-safety';
import { assertTrusted } from './trust';
import { ProgressLineBuffer } from '../progress/progress-events';
import {
  CancelToken, FixOptions, FixResult, ProgressSink, ScanCancelledError, ScanOptions, ScanResult, ScannerClient,
} from './types';

export interface CliConfig { command: string; scannerPath: string; isTrusted?: () => boolean }
interface RunOut { stdout: string; stderr: string; code: number; done?: Record<string, unknown> }

/** Cap on retained stdout/stderr text so a huge report cannot exhaust extension-host memory. */
const MAX_CAPTURE = 256 * 1024 * 1024;

export class CliScannerClient implements ScannerClient {
  constructor(private readonly getConfig: () => CliConfig) {}

  private run(args: string[], root: string, token: CancelToken, onProgress?: ProgressSink): Promise<RunOut> {
    const cfg = this.getConfig();
    try { assertTrusted(cfg.isTrusted); } catch (e) { return Promise.reject(e); }
    const plan = planSpawn(cfg.command, args);
    if (!plan.ok) { return Promise.reject(new Error(plan.error)); }
    const pathError = validateScannerPath(cfg.scannerPath);
    if (pathError) { return Promise.reject(new Error(pathError)); }
    const cwd = cfg.scannerPath ? path.resolve(root, cfg.scannerPath) : root;
    return new Promise((resolve, reject) => {
      // Never a shell: args stay an array so file names such as `a&calc.dart` are inert on every platform.
      const child = spawn(plan.exe, plan.args, { cwd, shell: false, windowsHide: true });
      let stdout = ''; let stderr = ''; let done: Record<string, unknown> | undefined;
      const lines = new ProgressLineBuffer((e) => { if (e.event === 'done') { done = e.summary; } onProgress?.(e); }, (l) => { stderr += `${l}\n`; });
      child.stdout.on('data', (d: Buffer) => { if (stdout.length < MAX_CAPTURE) { stdout += d.toString(); } });
      child.stderr.on('data', (d: Buffer) => lines.push(d.toString()));
      token.onCancel(() => child.kill());
      child.on('error', reject);
      child.on('close', (code) => { lines.end(); resolve({ stdout, stderr, code: code ?? 2, done }); });
    });
  }

  /** Exit 0/1 succeed (1 = findings), 130/143 are a cancel, anything else (2 = tool error) throws. */
  private check(r: RunOut, what: string): void {
    const kind = classifyExit(r.code);
    if (kind === 'cancelled') { throw new ScanCancelledError(); }
    if (kind === 'error') { throw new Error(`${what} failed: ${r.stderr.trim() || `exit code ${r.code}`}`); }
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

  refreshCatalog(root: string, token: CancelToken): Promise<string> {
    return this.text(['catalog', '--refresh'], root, token);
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
