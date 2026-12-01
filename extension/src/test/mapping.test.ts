import { describe, expect, it } from 'vitest';
import { findingToDiagnostic, normalizeEdits, planFixEdits, planIgnoreEdit, planImportEdit, toRange0, safetyAllowed, filterFindings } from '../core/mapping';
import { Finding } from '../core/types';

const R = { startLine: 10, startCol: 5, endLine: 10, endCol: 42 };
const imp = 'package:saropa_dart_utils/string/string_extensions.dart';
const finding = (over: Partial<Finding> = {}): Finding => ({
  kind: 'replaceable', ruleId: 'string.isNullOrEmpty', file: 'lib/a.dart', range: R, severity: 'info',
  message: 'Use isNullOrEmpty', confidence: 0.9,
  fix: { safety: 'safe', edits: [{ file: 'lib/a.dart', range: R, newText: 'x.isNullOrEmpty' }], addImports: [imp] },
  related: [{ file: 'lib/b.dart', range: R }], ...over,
});

describe('range conversion', () => {
  it('converts 1-based to 0-based', () => {
    expect(toRange0(R)).toEqual({ startLine: 9, startChar: 4, endLine: 9, endChar: 41 });
  });
  it('clamps at zero', () => {
    expect(toRange0({ startLine: 0, startCol: 0, endLine: 0, endCol: 0 }).startLine).toBe(0);
  });
});

describe('finding -> diagnostic', () => {
  it('maps severity, code, source, related', () => {
    const d = findingToDiagnostic(finding({ severity: 'warning' }));
    expect(d.severity).toBe('Warning');
    expect(d.code).toBe('string.isNullOrEmpty');
    expect(d.source).toBe('saropa_scan');
    expect(d.related[0].file).toBe('lib/b.dart');
    expect(d.related[0].range.startLine).toBe(9);
  });
  it('info -> Information', () => expect(findingToDiagnostic(finding()).severity).toBe('Information'));
});

describe('edits', () => {
  it('sorts bottom-up and drops overlaps', () => {
    const mk = (l: number, c1: number, c2: number) => ({ file: 'f', range: { startLine: l, startCol: c1, endLine: l, endCol: c2 }, newText: 'x' });
    const out = normalizeEdits([mk(1, 1, 5), mk(3, 1, 5), mk(3, 3, 8)]);
    expect(out.map((e) => `${e.range.startLine}:${e.range.startCol}`)).toEqual(['3:3', '1:1']);
  });
  it('plans fix edits with import fallback', () => {
    const edits = planFixEdits(finding(), 'lib/a.dart', "import 'dart:io';\n\nvoid f() {}\n");
    expect(edits).toHaveLength(2);
    expect(edits[0].range.startLine).toBe(9);
    expect(edits[1].newText).toContain(imp);
    expect(edits[1].range.startLine).toBe(1);
  });
  it('skips import when CLI already placed it or doc has it', () => {
    const f = finding();
    f.fix!.edits.push({ file: 'lib/a.dart', range: { startLine: 1, startCol: 1, endLine: 1, endCol: 1 }, newText: `import '${imp}';\n` });
    expect(planFixEdits(f, 'lib/a.dart', '')).toHaveLength(2);
    expect(planFixEdits(finding(), 'lib/a.dart', `import '${imp}';\n`)).toHaveLength(1);
  });
  it('ignores edits for other files', () => {
    expect(planFixEdits(finding(), 'lib/other.dart', '').filter((e) => e.newText === 'x.isNullOrEmpty')).toHaveLength(0);
  });
});

describe('planImportEdit', () => {
  it('inserts after last import, handling multi-line directives', () => {
    const t = "import 'a.dart';\nimport 'b.dart'\n  show X;\n\nvoid f(){}\n";
    expect(planImportEdit(t, imp)!.range.startLine).toBe(3);
  });
  it('inserts after library directive with blank line', () => {
    const e = planImportEdit('library foo;\n\nvoid f(){}\n', imp)!;
    expect(e.range.startLine).toBe(1);
    expect(e.newText.startsWith('\n')).toBe(true);
  });
  it('inserts after leading comments when no imports', () => {
    const e = planImportEdit('// header\n// more\nvoid f(){}\n', imp)!;
    expect(e.range.startLine).toBe(2);
  });
  it('inserts at line 0 for empty file', () => {
    const e = planImportEdit('', imp)!;
    expect(e.range.startLine).toBe(0);
    expect(e.newText).toBe(`import '${imp}';\n`);
  });
  it('preserves CRLF', () => {
    expect(planImportEdit("import 'a.dart';\r\nvoid f(){}", imp)!.newText).toContain('\r\n');
  });
  it('returns null if present', () => {
    expect(planImportEdit(`import "${imp}";`, imp)).toBeNull();
  });
});

describe('ignore + misc', () => {
  it('keeps indentation', () => {
    const e = planIgnoreEdit('    foo();', 4, 'r.x');
    expect(e.newText).toBe('    // saropa_scan:ignore r.x\n');
    expect(e.range.startLine).toBe(4);
  });
  it('safety ranking', () => {
    expect(safetyAllowed('safe', 'safe')).toBe(true);
    expect(safetyAllowed('review', 'safe')).toBe(false);
    expect(safetyAllowed('review', 'review')).toBe(true);
  });
  it('confidence filter', () => {
    expect(filterFindings([finding({ confidence: 0.5 }), finding()], 0.7)).toHaveLength(1);
  });
});

describe('withEol', () => {
  it('rewrites every line break to the document EOL', async () => {
    const { withEol } = await import('../core/mapping');
    expect(withEol('a\nb\r\nc', '\r\n')).toBe('a\r\nb\r\nc');
    expect(withEol('a\r\nb', '\n')).toBe('a\nb');
  });
});
