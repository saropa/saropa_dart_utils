/** vscode side of CLI discovery: resolves once per window, offers the verified download, tracks the CLI version and compatibility. */
import * as vscode from 'vscode';
import { BuildPlan } from './cli-build';
import { BUILD_DECLINED_KEY, announceBuild, offerScannerBuild } from './cli-build-offer';
import { CliResolution, DiscoveryDeps, discoverCli } from './cli-discovery';
import { declinedFor, discoveryDeps, isRejected, probeBuild, recordLaunch } from './cli-discovery-deps';
import { DECLINED_KEY, offerDownloadedCli } from './cli-download-offer';
import { blockersText, currentScanner, setupDeclined, setupImpossible } from './cli-setup-messages';
import { VerifyHost, confirmScanner } from './cli-verify';
import { cliCompatible, describeCli, rangeFromScannerVersion } from './policy';
import { warnUntrusted, warnWithScannerActions } from './scanner-warning';

/** A build plan with nothing blocking it. */
type OkPlan = Extract<BuildPlan, { ok: true }>;

export class CliManager {
  private resolved: Promise<CliResolution> | undefined;
  private version: string | undefined;
  private warned = false;
  private problemShown = false;
  /** True while the explicit "Set Up Scanner" command runs: that command is consent, and its blockers are always shown. */
  private setupRequested = false;
  /** True while the "Download scanner" command runs: a failed download then has to be shown. */
  private downloadRequested = false;
  /** True during "Set Up Scanner" until a binary rejected earlier has had its one new launch check. */
  private retryRejected = false;
  /** Resolutions that already ran in the launch check after a build, so setup does not launch them twice. */
  private readonly checked = new WeakSet<CliResolution>();

  /** `showLog` reveals the output channel from the build-failure notification; optional so existing construction keeps compiling. */
  constructor(private readonly ctx: vscode.ExtensionContext, private readonly log: (l: string) => void, private readonly showLog?: () => void) {
    // The resolution cached while untrusted has the build blocked; once trust is granted, drop it and resolve again so setup can run.
    ctx.subscriptions.push(vscode.workspace.onDidGrantWorkspaceTrust(() => { this.reset(); void this.resolve(); }));
  }

  /** The range this extension was tested against (derived from package.json `scannerVersion`). */
  get range(): string | undefined { return rangeFromScannerVersion((this.ctx.extension.packageJSON as { scannerVersion?: string })?.scannerVersion); }

  private scannerVersion(): string { return (this.ctx.extension.packageJSON as { scannerVersion?: string })?.scannerVersion ?? '0.1.0'; }

  /** True once this window warned that the scanner could not be set up, so the startup self-check does not repeat it. */
  get setupProblemShown(): boolean { return this.problemShown; }

  /** The discovery already under way or done. Never starts one, so reading it cannot raise a consent prompt. */
  pending(): Promise<CliResolution> | undefined { return this.resolved; }

  /** Forget the cached resolution (settings changed or a download finished). */
  reset(): void { this.resolved = undefined; }

  resolve(): Promise<CliResolution> {
    this.resolved ??= this.discover();
    return this.resolved;
  }

  /** Discovery inputs for this window; during "Set Up Scanner" a rejected binary stays visible until it is rechecked. */
  private deps(plan?: BuildPlan): DiscoveryDeps { return discoveryDeps(this.ctx, plan, this.retryRejected); }

  /**
   * Runs on the first resolve(), i.e. the first scan (or the activation status line), so setup needs no user command.
   * Order after the existing binary checks: build from source -> download -> dart run. Build comes first because the release
   * may 404; when the build cannot run, the fallback names exactly what is missing instead of failing with "Could not find package".
   */
  private async discover(): Promise<CliResolution> {
    const plan = await probeBuild(this.ctx);
    let r = await discoverCli(this.deps(plan));
    if (plan.ok) { r = await this.buildStep(r, plan); }
    if (r.source === 'download') { r = await this.offerDownload(plan); }
    if (r.source === 'dart-run') { this.explainFallback(plan); }
    if (r.warning) { this.log(`cli: ${r.warning}`); }
    this.log(`cli: ${describeCli(r.source, r.display, this.version)}`);
    return r;
  }

  /** Visible reason for landing on the slow fallback (never silent): what is missing, or that setup was declined. */
  private explainFallback(plan: BuildPlan): void {
    if (!plan.ok) {
      const text = setupImpossible(blockersText(plan.blockers));
      // Untrusted on activation: scanning is already disabled with its own log line, so a popup on every untrusted window would be
      // noise. The explicit "Set Up Scanner" command still shows it, so a deliberate action never ends silently.
      const untrusted = plan.blockers.includes('untrusted');
      if (untrusted && !this.setupRequested) { this.log(`cli: ${text}`); return; }
      this.warnSetupProblem(text, untrusted ? warnUntrusted : warnWithScannerActions);
      return;
    }
    if (declinedFor(this.ctx, plan.source.hash)) { this.warnSetupProblem(setupDeclined()); }
    // Logged only: the failure was warned about when it happened, and "Set Up Scanner" checks the binary again.
    if (isRejected(this.ctx, plan)) { this.log(`cli: not using ${plan.out}: it failed its launch check; "Set Up Scanner" checks it again`); }
  }

  /** A setup warning with its ways out. Not awaited: discovery must not wait for the notification. */
  private warnSetupProblem(text: string, warn: (t: string) => Promise<void> = warnWithScannerActions): void {
    this.problemShown = true;
    void warn(text);
  }

  /** The vscode side of verification and of the build offer: this window's log and output channel. */
  private host(): VerifyHost { return { log: this.log, showLog: () => this.showLog?.() }; }

  /** The build step: offers a build, or during "Set Up Scanner" rechecks a binary that was rejected earlier. */
  private async buildStep(r: CliResolution, plan: OkPlan): Promise<CliResolution> {
    if (r.source === 'build') { return this.offerBuild(plan); }
    if (r.source !== 'built' || !this.retryRejected || !isRejected(this.ctx, plan)) { return r; }
    return this.afterLaunch(r, plan, await confirmScanner(r, this.host()));
  }

  /** Offers the build (cli-build-offer.ts). A new binary is launched before success is announced; any failure falls through. */
  private async offerBuild(plan: OkPlan): Promise<CliResolution> {
    const out = await offerScannerBuild({ ...this.host(), ctx: this.ctx, requested: this.setupRequested }, plan);
    // The decline was just stored for this hash, so deps() reads it and discovery moves past the build step.
    if (out.kind === 'declined') { return discoverCli(this.deps(plan)); }
    // buildDeclined: the build had its turn. A failed one is not persisted, so the next window retries it (a network error in
    // pub get, say, may be gone by then); a successful one is found as `built` before this flag matters.
    const r = await discoverCli({ ...this.deps(plan), buildDeclined: true });
    if (out.kind === 'built') { return this.afterLaunch(r, plan, await announceBuild(r, { plan, version: out.version }, this.host())); }
    this.problemShown = true;
    return r;
  }

  /**
   * Keeps a binary that ran. One that did not is remembered as unusable, for later windows too, and discovery runs again
   * without it, which moves on to the download or the Dart fallback.
   */
  private async afterLaunch(r: CliResolution, plan: OkPlan, ran: boolean): Promise<CliResolution> {
    this.retryRejected = false;
    await recordLaunch(this.ctx, plan, ran);
    if (ran) { this.checked.add(r); return r; }
    this.problemShown = true;
    return discoverCli({ ...this.deps(plan), buildDeclined: true });
  }

  /** Offers the verified download (cli-download-offer.ts); when nothing was installed, discovery moves on to the Dart fallback. */
  private async offerDownload(plan?: BuildPlan): Promise<CliResolution> {
    const requested = this.setupRequested || this.downloadRequested;
    if (await offerDownloadedCli({ ...this.host(), ctx: this.ctx, version: this.scannerVersion(), requested })) { return discoverCli(this.deps(plan)); }
    // buildDeclined: the build step already ran (or was declined) before the download, so the next stop is the dart-run fallback.
    return discoverCli({ ...this.deps(plan), downloadDeclined: true, buildDeclined: true });
  }

  /**
   * Handler for `saropaUtils.setupScanner`: running it is consent, so earlier "no" answers (build and download) are cleared and
   * setup runs again immediately. Always ends with a visible message naming the scanner now in use (or the fallback reason).
   */
  async setup(): Promise<void> {
    await this.ctx.globalState.update(BUILD_DECLINED_KEY, undefined);
    await this.ctx.globalState.update(DECLINED_KEY, false);
    // In-memory consent for this run only: the hash is not known until the probe, and offerBuild stores it once it is.
    // A rebuild happens only when the bundled source hash differs (built-<hash> missing); an unchanged source reuses the cache.
    this.setupRequested = true;
    this.retryRejected = true;
    this.reset();
    let r: CliResolution;
    try { r = await this.resolve(); } finally { this.setupRequested = false; this.retryRejected = false; }
    // Untrusted on the fallback: explainFallback has just said that trust is needed, and nothing may be launched.
    if (r.source === 'dart-run' && !vscode.workspace.isTrusted) { return; }
    // Discovery only proves that a file is there (or names a command): it is launched before being reported as the scanner in use.
    if (this.checked.has(r) || await confirmScanner(r, this.host())) { void vscode.window.showInformationMessage(currentScanner(await this.describe())); }
  }

  /** Command `saropaUtils.downloadCli`: clears an earlier "no" and offers again. */
  async retryDownload(): Promise<void> {
    await this.ctx.globalState.update(DECLINED_KEY, false);
    this.downloadRequested = true;
    this.reset();
    try { await this.resolve(); } finally { this.downloadRequested = false; }
  }

  /** Called with the version `doctor` reports; warns once per session when it is outside the tested range. */
  noteVersion(v: string | undefined): void {
    this.version = v;
    if (v && !cliCompatible(v, this.range) && !this.warned) {
      this.warned = true;
      void vscode.window.showWarningMessage(`Saropa Utils: scanner ${v} is outside the range this extension was tested with (${this.range}). Results may be wrong; update the extension or the scanner.`, 'Download scanner')
        .then((c) => { if (c) { void this.retryDownload(); } });
    }
  }

  /** `bundled with the extension (linux-x64), version 0.2.0` for the Report screen and tooltips. */
  async describe(): Promise<string> {
    const r = await this.resolve();
    const bad = this.version && !cliCompatible(this.version, this.range) ? ` (outside tested range ${this.range})` : '';
    return `scanner: ${describeCli(r.source, r.display, this.version)}${bad}`;
  }
}
