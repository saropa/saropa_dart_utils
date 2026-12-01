/** Pure mapping between contract Findings and VS Code diagnostics/edits (no vscode import). */
import { Edit, Finding, Range0, Range1, Safety, TextEdit0 } from './types';

export function toRange0(r: Range1): Range0 {
  return {
    startLine: Math.max(0, r.startLine - 1),
    startChar: Math.max(0, r.startCol - 1),
    endLine: Math.max(0, r.endLine - 1),
    endChar: Math.max(0, r.endCol - 1),
  };
}

export type SeverityName = 'Warning' | 'Information';
export function severityName(f: Pick<Finding, 'severity'>): SeverityName {
  return f.severity === 'warning' ? 'Warning' : 'Information';
}

export interface DiagnosticModel {
  range: Range0;
  severity: SeverityName;
  message: string;
  code: string;
  source: 'saropa_scan';
  related: { file: string; range: Range0; message: string }[];
}

export function findingToDiagnostic(f: Finding): DiagnosticModel {
  return {
    range: toRange0(f.range),
    severity: severityName(f),
    message: f.message,
    code: f.ruleId,
    source: 'saropa_scan',
    related: (f.related ?? []).map((r) => ({
      file: r.file,
      range: toRange0(r.range),
      message: r.message ?? 'Related occurrence',
    })),
  };
}

export function groupBy<T>(items: T[], key: (t: T) => string): Map<string, T[]> {
  const m = new Map<string, T[]>();
  for (const i of items) {
    const k = key(i);
    const a = m.get(k);
    if (a) {a.push(i);} else {m.set(k, [i]);}
  }
  return m;
}

export function filterFindings(fs: Finding[], minConfidence: number): Finding[] {
  return fs.filter((f) => (f.confidence ?? 1) >= minConfidence);
}

const SAFETY_RANK: Record<Safety, number> = { safe: 0, review: 1, unsafe: 2 };
export function safetyAllowed(s: Safety, max: Safety): boolean {
  return SAFETY_RANK[s] <= SAFETY_RANK[max];
}

export function isCluster(f: Finding): boolean {
  return f.kind === 'duplicate' || f.kind === 'near-duplicate';
}

/** Cluster key: shared hash if present, else ruleId. */
export function clusterKey(f: Finding): string {
  return f.hash ?? f.ruleId;
}

/** Edits sorted bottom-up; overlapping edits dropped (contract says non-overlapping, be defensive). */
export function normalizeEdits(edits: Edit[]): Edit[] {
  const sorted = [...edits].sort((a, b) =>
    b.range.startLine - a.range.startLine || b.range.startCol - a.range.startCol);
  const out: Edit[] = [];
  for (const e of sorted) {
    const prev = out[out.length - 1];
    if (prev && (e.range.endLine > prev.range.startLine ||
      (e.range.endLine === prev.range.startLine && e.range.endCol > prev.range.startCol))) {continue;}
    out.push(e);
  }
  return out;
}

export function editToTextEdit(e: Edit): TextEdit0 {
  return { range: toRange0(e.range), newText: e.newText };
}

/**
 * Plan where to insert an import when the CLI did not place it. Returns null when already imported.
 * Placement: after the last existing `import`/`export` directive (keeping `package:` imports sorted
 * is left to `dart format`/lints); else after `library`/`part of` directive; else after leading
 * comments/shebang; else line 0.
 */
export function planImportEdit(docText: string, importUri: string): TextEdit0 | null {
  const lines = docText.split(/\r?\n/);
  const eol = docText.includes('\r\n') ? '\r\n' : '\n';
  const already = new RegExp(`^\\s*import\\s+['"]${escapeRe(importUri)}['"]`);
  if (lines.some((l) => already.test(l))) {return null;}
  const text = `import '${importUri}';`;

  let lastImport = -1;
  let libraryLine = -1;
  for (let i = 0; i < lines.length; i++) {
    const l = lines[i];
    if (/^\s*(import|export)\s/.test(l)) {
      // advance to the end of a possibly multi-line directive
      let j = i;
      while (j < lines.length && !lines[j].includes(';')) {j++;}
      lastImport = Math.min(j, lines.length - 1);
      i = lastImport;
    } else if (/^\s*(library|part of)\b/.test(l) && lastImport < 0) {
      let j = i;
      while (j < lines.length && !lines[j].includes(';')) {j++;}
      libraryLine = Math.min(j, lines.length - 1);
      i = libraryLine;
    }
  }
  const at = (line: number, prefix: string, suffix: string): TextEdit0 => ({
    range: { startLine: line, startChar: 0, endLine: line, endChar: 0 },
    newText: prefix + text + eol + suffix,
  });
  if (lastImport >= 0) {return at(lastImport + 1, '', '');}
  if (libraryLine >= 0) {return at(libraryLine + 1, eol, '');}
  // after leading comment / shebang block
  let i = 0;
  while (i < lines.length && /^\s*(\/\/|#!|\/\*|\*)/.test(lines[i])) {i++;}
  if (i > 0 && i < lines.length) {return at(i, '', eol);}
  return at(0, '', lines.length > 0 && lines[0].trim() !== '' ? eol : '');
}

function escapeRe(s: string): string { return s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&'); }

/**
 * Only `package:saropa_dart_utils/...` imports with a safe character set are ever inserted into user source:
 * a hostile finding (repo-supplied catalog or library index) must not be able to add other imports.
 * Mirrors the scanner's `isAllowedFixImportUri`.
 */
export function isAllowedImportUri(uri: string): boolean {
  return /^package:saropa_dart_utils\/[A-Za-z0-9_./-]+\.dart$/.test(uri) && !uri.includes('..');
}

/** Edits for one file: finding edits for that file + import edits (once per import). */
export function planFixEdits(f: Finding, file: string, docText: string): TextEdit0[] {
  if (!f.fix) {return [];}
  const mine = normalizeEdits(f.fix.edits.filter((e) => e.file === file)).map(editToTextEdit);
  const imports: TextEdit0[] = [];
  const cliPlacedImports = new Set(
    f.fix.edits.filter((e) => e.file === file && /^\s*import\s/.test(e.newText)).map((e) => e.newText));
  for (const uri of f.fix.addImports ?? []) {
    if (!isAllowedImportUri(uri)) {continue;}
    if ([...cliPlacedImports].some((t) => t.includes(uri))) {continue;}
    const ie = planImportEdit(docText, uri);
    if (ie) {imports.push(ie);}
  }
  return [...mine, ...imports];
}

/** Rewrite every line break in `text` to `eol` so inserted text matches the document (a CRLF file never gets bare LFs). */
export const withEol = (text: string, eol: string): string => text.replace(/\r\n|\n|\r/g, eol);

export const IGNORE_PREFIX = '// saropa_scan:ignore';
export function planIgnoreEdit(lineText: string, line0: number, ruleId: string, eol = '\n'): TextEdit0 {
  const indent = /^\s*/.exec(lineText)?.[0] ?? '';
  return {
    range: { startLine: line0, startChar: 0, endLine: line0, endChar: 0 },
    newText: `${indent}${IGNORE_PREFIX} ${ruleId}${eol}`,
  };
}

/** Short title for a "Replace with ..." action. */
export function replacementTitle(f: Finding): string {
  const t = f.fix?.edits.find((e) => e.file === f.file)?.newText?.trim() ?? '';
  const one = t.split(/\r?\n/)[0];
  return one ? `Replace with ${one.length > 50 ? one.slice(0, 47) + '...' : one}` : `Apply fix for ${f.ruleId}`;
}

/** `string.nullIfEmpty` -> `nullIfEmpty`: the util member name a developer recognises. */
export const utilMember = (ruleId: string): string => ruleId.slice(ruleId.lastIndexOf('.') + 1) || ruleId;
