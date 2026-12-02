/** Commands for version sync: check, add, upgrade, "upgrade then replace", download the scanner. */
import * as vscode from 'vscode';
import type { CommandDeps } from '../commands';
import { findingId } from '../core/ids';
import { addPackage, upgradePackage } from './package-actions';
import { findingMinVersion } from './needs-upgrade';
import { UTILS_PACKAGE } from './pubspec-parse';
import { formatVersionLine } from './version-info';
import { maxVersion } from './semver';

type Reg = (id: string, fn: (...a: never[]) => unknown) => void;

export function registerVersionCommands(d: CommandDeps, reg: Reg): void {
  reg('checkVersions', async () => {
    const info = await d.versions.refresh();
    void vscode.window.showInformationMessage(`Saropa Utils: ${formatVersionLine(info)}`);
  });
  reg('addPackage', async () => {
    const info = await d.versions.refresh();
    const targets = info.projects.filter((p) => !p.installed && !p.aggregator);
    if (targets.length === 0) { void vscode.window.showInformationMessage(`Saropa Utils: no package without ${UTILS_PACKAGE} found.`); return; }
    if (await addPackage(targets)) { await d.versions.refresh(); }
  });
  reg('upgradePackage', async () => {
    const info = await d.versions.refresh();
    const targets = info.projects.filter((p) => p.installed && p.source !== 'path');
    if (targets.length === 0) { void vscode.window.showInformationMessage(`Saropa Utils: ${UTILS_PACKAGE} is not a hosted dependency here.`); return; }
    if (await upgradePackage(targets, maxVersion(info.catalogTarget, info.latest))) { await d.versions.refresh(); }
  });
  reg('upgradeThenFix', async (arg?: unknown) => {
    const id = arg && typeof arg === 'object' ? (arg as { id?: unknown }).id : undefined;
    const f = typeof id === 'string' ? d.store.all().find((x) => findingId(x) === id) : undefined;
    if (!f) { return; }
    const info = await d.versions.refresh();
    const targets = info.projects.filter((p) => p.installed && p.source !== 'path');
    if (targets.length > 0 && await upgradePackage(targets, findingMinVersion(f) ?? info.catalogTarget)) {
      await d.versions.refresh();
      await vscode.commands.executeCommand('saropaUtils.fixFinding', { id });
    }
  });
  reg('downloadCli', () => d.cli.retryDownload());
  // Manual re-run of scanner self-setup (normally triggered automatically by the first scan); clears earlier "no" answers.
  reg('setupScanner', () => d.cli.setup());
}
