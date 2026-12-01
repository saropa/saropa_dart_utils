/** Publishes store contents to the Problems panel, capped for very large result sets. */
import * as vscode from 'vscode';
import { findingToDiagnostic } from '../core/mapping';
import { FindingStore } from '../core/store';
import { upgradeNote } from '../versions/needs-upgrade';
import { fileUri, toVsRange } from './actions';

/** Returns how many findings were withheld because of `maxFindings`. */
export function publishDiagnostics(diags: vscode.DiagnosticCollection, store: FindingStore, root: string,
  limits: { maxFindings: number; installed?: () => string | undefined }): number {
  const { maxFindings, installed = (): undefined => undefined } = limits;
  diags.clear();
  let budget = maxFindings;
  let withheld = 0;
  for (const file of store.files()) {
    const all = store.forFile(file);
    const list = all.slice(0, Math.max(0, budget));
    budget -= list.length;
    withheld += all.length - list.length;
    diags.set(fileUri(root, file), list.map((f) => {
      const m = findingToDiagnostic(f);
      const note = upgradeNote(f, installed());
      const d = new vscode.Diagnostic(toVsRange(m.range), note ? `${m.message} (${note})` : m.message,
        m.severity === 'Warning' ? vscode.DiagnosticSeverity.Warning : vscode.DiagnosticSeverity.Information);
      d.code = m.code; d.source = m.source;
      d.relatedInformation = m.related.map((r) =>
        new vscode.DiagnosticRelatedInformation(new vscode.Location(fileUri(root, r.file), toVsRange(r.range)), r.message));
      return d;
    }));
  }
  return withheld;
}
