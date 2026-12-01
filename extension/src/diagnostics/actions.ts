/** Quick fixes, ignore comments and bulk WorkspaceEdit building. */
import * as vscode from 'vscode';
import { isSafeRelativePath } from '../core/safe-path';
import { FindingStore } from '../core/store';
import { Finding, Range0, Safety } from '../core/types';
import { upgradeNote } from '../versions/needs-upgrade';
import { findingId } from '../core/ids';
import { IGNORE_PREFIX, planFixEdits, planIgnoreEdit, replacementTitle, safetyAllowed, withEol } from '../core/mapping';

export const toVsRange = (r: Range0): vscode.Range => new vscode.Range(r.startLine, r.startChar, r.endLine, r.endChar);

/** Findings come from CLI output (untrusted): refuse any path that is not workspace-relative. */
export function fileUri(root: string, file: string): vscode.Uri {
  if (!isSafeRelativePath(file)) { throw new Error(`Refused unsafe path from scanner output: ${file}`); }
  return vscode.Uri.joinPath(vscode.Uri.file(root), file);
}

/** True when an identical import line was already planned for this file (and records it otherwise). */
function isDuplicateImport(done: Set<string>, file: string, text: string): boolean {
  if (!/^import\s/.test(text)) {
    return false;
  }
  const key = `${file}|${text}`;
  if (done.has(key)) {
    return true;
  }
  done.add(key);
  return false;
}

async function addFileEdits(we: vscode.WorkspaceEdit, root: string, f: Finding, ctx: { file: string; importsDone: Set<string> }): Promise<void> {
  const { file, importsDone } = ctx;
  const uri = fileUri(root, file);
  const doc = await vscode.workspace.openTextDocument(uri);
  const eol = doc.eol === vscode.EndOfLine.CRLF ? '\r\n' : '\n';
  for (const e of planFixEdits(f, file, doc.getText())) {
    if (!isDuplicateImport(importsDone, file, e.newText)) {
      we.replace(uri, toVsRange(e.range), withEol(e.newText, eol));
    }
  }
}

/** Build one WorkspaceEdit for many findings (imports de-duplicated per file). */
export async function buildWorkspaceEdit(root: string, findings: Finding[]): Promise<vscode.WorkspaceEdit> {
  const we = new vscode.WorkspaceEdit();
  const importsDone = new Set<string>();
  const covered: { file: string; r: Finding['range'] }[] = [];
  for (const f of findings) {
    if (!f.fix) {continue;}
    // skip fixes overlapping an already-planned one in the same file
    const overlap = covered.some((c) => c.file === f.file &&
      !(f.range.endLine < c.r.startLine || f.range.startLine > c.r.endLine));
    if (overlap) {continue;}
    covered.push({ file: f.file, r: f.range });
    for (const file of new Set(f.fix.edits.map((e) => e.file))) {
      await addFileEdits(we, root, f, { file, importsDone });
    }
  }
  return we;
}

export class ScanCodeActions implements vscode.CodeActionProvider {
  static readonly kinds = [vscode.CodeActionKind.QuickFix];
  constructor(private readonly store: FindingStore, private readonly root: () => string,
    private readonly maxSafety: () => Safety, private readonly installed: () => string | undefined = () => undefined) {}

  async provideCodeActions(doc: vscode.TextDocument, _r: vscode.Range, ctx: vscode.CodeActionContext): Promise<vscode.CodeAction[]> {
    const root = this.root();
    const rel = vscode.workspace.asRelativePath(doc.uri, false);
    const out: vscode.CodeAction[] = [];
    for (const d of ctx.diagnostics) {
      if (d.source !== 'saropa_scan') {continue;}
      const ruleId = typeof d.code === 'object' ? String(d.code.value) : String(d.code);
      const f = this.store.forFile(rel).find((x) => x.ruleId === ruleId &&
        x.range.startLine - 1 === d.range.start.line && x.range.startCol - 1 === d.range.start.character);
      if (!f) {continue;}
      const note = f.fix ? upgradeNote(f, this.installed()) : undefined;
      if (f.fix && note) {
        // The replacement would not compile against the installed version: upgrade first, then apply the fix.
        const up = new vscode.CodeAction(`Upgrade package then replace (${note})`, vscode.CodeActionKind.QuickFix);
        up.diagnostics = [d];
        up.command = { command: 'saropaUtils.upgradeThenFix', title: 'Upgrade package then replace', arguments: [{ id: findingId(f) }] };
        out.push(up);
      } else if (f.fix) {
        const a = new vscode.CodeAction(replacementTitle(f), vscode.CodeActionKind.QuickFix);
        a.diagnostics = [d]; a.isPreferred = safetyAllowed(f.fix.safety, this.maxSafety()) && f.fix.safety === "safe";
        a.edit = await buildWorkspaceEdit(root, [f]);
        out.push(a);
        const sameRule = this.store.forFile(rel).filter((x) => x.ruleId === ruleId && x.fix);
        if (sameRule.length > 1) {
          const all = new vscode.CodeAction(`Replace all ${ruleId} in file`, vscode.CodeActionKind.QuickFix);
          all.diagnostics = [d]; all.edit = await buildWorkspaceEdit(root, sameRule);
          out.push(all);
        }
        const ws = this.store.all().filter((x) => x.ruleId === ruleId && x.fix && safetyAllowed(x.fix.safety, 'safe'));
        if (ws.length > 1) {
          const wa = new vscode.CodeAction(`Replace all ${ruleId} in workspace (safe only)`, vscode.CodeActionKind.QuickFix);
          wa.diagnostics = [d]; wa.edit = await buildWorkspaceEdit(root, ws);
          out.push(wa);
        }
      }
      const line = doc.lineAt(d.range.start.line);
      if (!line.text.includes(IGNORE_PREFIX)) {
        const ig = new vscode.CodeAction(`Ignore ${ruleId} here`, vscode.CodeActionKind.QuickFix);
        ig.diagnostics = [d];
        const e = planIgnoreEdit(line.text, line.lineNumber, ruleId, doc.eol === vscode.EndOfLine.CRLF ? '\r\n' : '\n');
        ig.edit = new vscode.WorkspaceEdit();
        ig.edit.insert(doc.uri, new vscode.Position(e.range.startLine, 0), e.newText);
        out.push(ig);
      }
    }
    return out;
  }
}
