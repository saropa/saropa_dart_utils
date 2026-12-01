/** Real ScannerClient: async-spawns the Dart CLI (never blocks the extension host) and parses stderr progress. */
import { spawn } from 'child_process';
import * as path from 'path';
import { buildDupesArgs, buildExcludeArgs, buildFixArgs, buildScanArgs, parseFindings } from './cli';
import { planSpawn, validateScannerPath } from './spawn-safety';
import { assertTrusted } from './trust';
import { ProgressLineBuffer } from '../progress/progress-events';
import {
  CancelToken, FixOptions, ScanAction, FixResult, ProgressSink, ScanOptions, ScanResult, ScannerClient,
} from './types';

export interface CliConfig { command: string; scannerPath: string; isTrusted?: () => boolean }
interface RunOut { stdout: string; stderr: string; code: number }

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
      let stdout = ''; let stderr = '';
      const lines = new ProgressLineBuffer((e) => onProgress?.(e), (l) => { stderr += `${l}\n`; });
      child.stdout.on('data', (d: Buffer) => { if (stdout.length < MAX_CAPTURE) { stdout += d.toString(); } });
      child.stderr.on('data', (d: Buffer) => lines.push(d.toString()));
      token.onCancel(() => child.kill());
      child.on('error', reject);
      child.on('close', (code) => { lines.end(); resolve({ stdout, stderr, code: code ?? 2 }); });
    });
  }

  previewCommand(root: string, action: ScanAction): string {
    const cfg = this.getConfig();
    const sample = action === 'fix' ? ['fix', root] : [action, root];
    const plan = planSpawn(cfg.command, sample);
    return plan.ok ? plan.display : `Invalid command: ${plan.error ?? ''}`;
  }

  private async findings(args: string[], opts: ScanOptions, token: CancelToken, on?: ProgressSink): Promise<ScanResult> {
    const r = await this.run(args, opts.workspaceRoot, token, on);
    if (r.code === 2) { throw new Error(`saropa_scan failed: ${r.stderr.trim() || 'exit code 2'}`); }
    return { findings: parseFindings(r.stdout), exitCode: r.code, stderr: r.stderr };
  }

  scan(opts: ScanOptions, token: CancelToken, on?: ProgressSink): Promise<ScanResult> {
    const file = opts.file ? path.resolve(opts.workspaceRoot, opts.file) : undefined;
    return this.findings(buildScanArgs({ ...opts, file }), opts, token, on);
  }

  dupes(opts: ScanOptions, token: CancelToken, on?: ProgressSink): Promise<ScanResult> {
    return this.findings(buildDupesArgs(opts), opts, token, on);
  }

  async fix(opts: FixOptions, token: CancelToken, on?: ProgressSink): Promise<FixResult> {
    const r = await this.run(buildFixArgs(opts), opts.workspaceRoot, token, on);
    if (r.code === 2) { throw new Error(`saropa_scan fix failed: ${r.stderr.trim() || 'exit code 2'}`); }
    return { exitCode: r.code, stdout: r.stdout, stderr: r.stderr };
  }

  async refreshCatalog(root: string, token: CancelToken): Promise<string> {
    const r = await this.run(['catalog', '--refresh'], root, token);
    if (r.code !== 0) { throw new Error(r.stderr.trim() || `exit code ${r.code}`); }
    return r.stdout;
  }

  async excludeList(root: string, token: CancelToken): Promise<string[]> {
    const r = await this.run(buildExcludeArgs(root, 'list'), root, token);
    if (r.code !== 0) { throw new Error(r.stderr.trim() || `exit code ${r.code}`); }
    return r.stdout.split(/\r?\n/).map((l) => l.trim()).filter((l) => l.length > 0);
  }

  async excludeAdd(root: string, glob: string, token: CancelToken): Promise<void> {
    const r = await this.run(buildExcludeArgs(root, 'add', glob), root, token);
    if (r.code !== 0) { throw new Error(r.stderr.trim() || `exit code ${r.code}`); }
  }

  async excludeRemove(root: string, glob: string, token: CancelToken): Promise<void> {
    const r = await this.run(buildExcludeArgs(root, 'remove', glob), root, token);
    if (r.code !== 0) { throw new Error(r.stderr.trim() || `exit code ${r.code}`); }
  }
}
