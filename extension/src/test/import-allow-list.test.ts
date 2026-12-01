import { describe, expect, it } from 'vitest';
import { isAllowedImportUri, planFixEdits } from '../core/mapping';
import { Finding } from '../core/types';

describe('import allow-list', () => {
  it('accepts only package:saropa_dart_utils dart files', () => {
    expect(isAllowedImportUri('package:saropa_dart_utils/saropa_dart_utils.dart')).toBe(true);
    expect(isAllowedImportUri('package:saropa_dart_utils/string/string_extensions.dart')).toBe(true);
    for (const bad of ['package:evil/x.dart', 'dart:io', "package:saropa_dart_utils/a.dart';\nimport 'dart:io",
      'package:saropa_dart_utils/../x.dart', 'file:///etc/passwd', '', 'package:saropa_dart_utils/a b.dart']) {
      expect(isAllowedImportUri(bad)).toBe(false);
    }
  });

  it('never plans an import edit for a hostile addImports entry', () => {
    const f = { kind: 'replaceable', ruleId: 'x', file: 'lib/a.dart', range: { startLine: 1, startCol: 1, endLine: 1, endCol: 2 }, severity: 'info', message: 'm', snippet: '', hash: '', related: [], confidence: 1,
      fix: { safety: 'review', edits: [], addImports: ['package:evil/x.dart', 'dart:io'] } } as unknown as Finding;
    expect(planFixEdits(f, 'lib/a.dart', "import 'dart:async';\n\nvoid main() {}\n")).toEqual([]);
  });
});
