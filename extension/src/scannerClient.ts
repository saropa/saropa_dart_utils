import { spawn } from 'child_process';
import * as path from 'path';
import { buildScanArgs, parseFindings, splitCommand } from './cli';
import { CancelToken, ScanOptions, ScanResult, ScannerClient } from './types';

export interface CliConfig { command: string; scannerPath: string }

/** Real implementation: spawns the Dart CLI. */
export class CliScannerClient implements ScannerClient {
  constructor(private readonly getConfig: () => CliConfig) {}

  private run(args: string[], root: string, token: CancelToken): Promise<{ stdout: string; stderr: string; code: number }> {
    const cfg = this.getConfig();
    const [exe, ...base] = splitCommand(cfg.command);
    if (!exe) return Promise.reject(new Error('saropaScan.command is empty'));
    const cwd = cfg.scannerPath ? path.resolve(root, cfg.scannerPath) : root;
    return new Promise((resolve, reject) => {
      const child = spawn(exe, [...base, ...args], { cwd, shell: process.platform === 'win32' });
      let stdout = ''; let stderr = '';
      child.stdout.on('data', (d: Buffer) => { stdout += d.toString(); });
      child.stderr.on('data', (d: Buffer) => { stderr += d.toString(); });
      token.onCancel(() => child.kill());
      child.on('error', reject);
      child.on('close', (code) => resolve({ stdout, stderr, code: code ?? 2 }));
    });
  }

  async scan(opts: ScanOptions, token: CancelToken): Promise<ScanResult> {
    const args = buildScanArgs({ ...opts, file: opts.file ? path.resolve(opts.workspaceRoot, opts.file) : undefined });
    const r = await this.run(args, opts.workspaceRoot, token);
    if (r.code === 2) throw new Error(`saropa_scan failed: ${r.stderr.trim() || 'exit code 2'}`);
    return { findings: parseFindings(r.stdout), exitCode: r.code, stderr: r.stderr };
  }

  async refreshCatalog(root: string, token: CancelToken): Promise<string> {
    const r = await this.run(['catalog', '--refresh'], root, token);
    if (r.code !== 0) throw new Error(r.stderr.trim() || `exit code ${r.code}`);
    return r.stdout;
  }
}
