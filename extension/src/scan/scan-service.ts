/** Orchestrates scan/dupes/fix runs: cancels the previous run, tracks progress state, updates the store. No vscode. */
import * as path from 'path';
import { UNTRUSTED_MESSAGE } from '../core/trust';
import { relativeInside } from '../core/safe-path';
import { Token } from '../core/cancel-token';
import { filterFindings, isCluster } from '../core/mapping';
import { ScannerSettings } from '../core/settings';
import { FindingStore } from '../core/store';
import { Finding, FixOptions, ScanAction, ScanCancelledError, ScanOptions, ScannerClient } from '../core/types';
import { ProgressEvent } from '../progress/progress-events';
import { ProgressState, beginState, idleState, reduceProgress } from '../progress/progress-state';

export type StateListener = (s: ProgressState) => void;

export interface ServiceDeps {
  client: ScannerClient;
  store: FindingStore;
  root: () => string;
  settings: () => ScannerSettings;
  excludes: () => string[];
  log: (line: string) => void;
  /** Workspace Trust gate; when it returns false no run starts. Omitted in tests. */
  isTrusted?: () => boolean;
}

export class ScanService {
  private current: Token | undefined;
  private runningAction: ScanAction | undefined;
  private state: ProgressState = idleState();
  private readonly listeners = new Set<StateListener>();
  private seq = 0;

  constructor(private readonly d: ServiceDeps) {}

  get progress(): ProgressState { return this.state; }
  get isRunning(): boolean { return this.state.running; }
  /** True while a workspace-wide run is active or queued (single-file scans must not preempt it). */
  get workspaceBusy(): boolean { return (this.state.running && !this.singleFile) || this.queued > 0; }
  /** Explicit runs waiting behind the active one. */
  private queued = 0;
  /** Bumped by cancel() so runs queued before it are dropped. */
  private epoch = 0;
  private tail: Promise<void> = Promise.resolve();
  private singleFile = false;

  onDidChange(l: StateListener): () => void { this.listeners.add(l); return () => this.listeners.delete(l); }

  private set(s: ProgressState): void { this.state = s; this.listeners.forEach((l) => l(s)); }

  cancel(): void {
    this.epoch++;
    if (!this.current) { return; }
    this.current.cancel();
    this.set({ ...this.state, running: false, cancelled: true });
  }

  private baseOptions(file?: string): ScanOptions {
    const s = this.d.settings();
    return { workspaceRoot: this.d.root(), file, minConfidence: s.minConfidence, exclude: this.d.excludes(),
      jobs: s.jobs, lowPriority: s.lowPriorityMode, changedSince: file ? undefined : s.changedSince || undefined,
      noLog: file !== undefined, complexityWeight: s.dupesComplexityWeight };
  }

  /**
   * Start a run. Only ONE scan runs per window at any time (MAX_PARALLEL_SCANS): by default a new request cancels the
   * running one (save-triggered scans); with `queue` (explicit commands) it waits its turn, except that it cancels a running
   * single-file save scan, which is cheap to redo. Resolves when finished (errors are captured in state).
   */
  run(action: ScanAction, file?: string, opts?: { queue?: boolean }): Promise<void> {
    if (!opts?.queue) { return this.runNow(action, file); }
    if (this.state.running && this.singleFile) { this.current?.cancel(); }
    this.queued++;
    const epoch = this.epoch;
    const p = this.tail.then(() => { this.queued--; return epoch === this.epoch ? this.runNow(action, file) : undefined; });
    this.tail = p.catch(() => undefined);
    return p;
  }

  private async runNow(action: ScanAction, file?: string): Promise<void> {
    const root = this.d.root();
    if (!root) { this.set({ ...idleState(), error: 'Open a workspace folder first.' }); return; }
    if (this.d.isTrusted && !this.d.isTrusted()) { this.set({ ...idleState(), error: UNTRUSTED_MESSAGE }); return; }
    this.current?.cancel();
    const token = new Token();
    this.current = token;
    const id = ++this.seq;
    this.runningAction = action;
    this.singleFile = file !== undefined;
    this.set(beginState(action));
    const on = (e: ProgressEvent): void => { if (id === this.seq && !token.cancelled) { this.set(reduceProgress(this.state, e)); } };
    this.d.log(`${action} start ${file ?? '<workspace>'}`);
    try {
      await this.execute(action, file, token, on);
      if (id === this.seq && !token.cancelled) { this.finish(); }
    } catch (e) {
      if (id !== this.seq || token.cancelled) { return; }
      if (e instanceof ScanCancelledError) { this.set({ ...this.state, running: false, cancelled: true }); return; }
      const message = e instanceof Error ? e.message : String(e);
      this.d.log(`${action} error: ${message}`);
      this.set({ ...this.state, running: false, error: message });
    } finally {
      if (id === this.seq) { this.current = undefined; this.runningAction = undefined; }
    }
  }

  private finish(): void {
    const s = this.state;
    this.set(s.running ? { ...s, running: false, phase: 'done', done: s.total, etaMs: 0 } : s);
  }

  private async execute(action: ScanAction, file: string | undefined, token: Token, on: (e: ProgressEvent) => void): Promise<void> {
    const opts = this.baseOptions(file);
    const minConf = opts.minConfidence;
    if (action === 'fix') {
      const st = this.d.settings();
      const fo: FixOptions = { ...opts, safety: st.safetyLevel, comment: st.fixComment, git: st.fixGit, commitPer: st.fixCommitPer };
      const r = await this.d.client.fix(fo, token, on);
      this.d.log(`fix done: exit ${r.exitCode}`);
      return;
    }
    const res = action === 'dupes' ? await this.d.client.dupes(opts, token, on) : await this.d.client.scan(opts, token, on);
    if (token.cancelled) { return; }
    this.apply(action, file, filterFindings(res.findings, minConf));
    const hidden = res.hidden ? `, ${res.hidden} hidden below the confidence threshold` : '';
    this.d.log(`${action} done: ${res.findings.length} finding(s)${hidden}, exit ${res.exitCode}`);
  }

  private apply(action: ScanAction, file: string | undefined, fs: Finding[]): void {
    const store = this.d.store;
    if (file) { store.replaceFile((relativeInside(this.d.root(), path.resolve(this.d.root(), file)) ?? path.relative(this.d.root(), path.resolve(this.d.root(), file)).split(path.sep).join('/')), fs); }
    else if (action === 'dupes') { store.setAll([...store.all().filter((f) => !isCluster(f)), ...fs]); }
    else { store.setAll([...fs, ...(fs.some(isCluster) ? [] : store.all().filter(isCluster))]); }
  }

  /** The action of the in-flight run, if any. */
  get action(): ScanAction | undefined { return this.runningAction; }
}
