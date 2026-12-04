/// Single entry point of the optional `--resolve` layer (see WIRING.md).
library;

import 'dart:io';

import 'package:path/path.dart' as p;

import '../catalog/catalog.dart';
import '../models.dart';
import 'type_verifier.dart';

export 'type_verifier.dart' show TypeVerifier;

/// Verifies replaceable findings against resolved receiver types.
///
/// * receiver type provably differs from the entry's `receiverType`: dropped
/// * proven: confidence raised (+0.05, max 0.99)
/// * unknown: a `safe` fix is downgraded to `review`
///
/// Findings that are not `replaceable`, or whose rule has no `receiverType`,
/// pass through unchanged. [catalog] defaults to the packaged catalog; [verifier]
/// may be supplied (and is then not disposed). [onWarning] receives degradation
/// notes such as a missing `pub get`. Never throws on resolution failure.
Future<List<Finding>> verifyFindings(
  List<Finding> findings,
  String root, {
  Iterable<CatalogEntry>? catalog,
  TypeVerifier? verifier,
  void Function(String message)? onWarning,
}) async {
  final entries = catalog ?? loadCatalog(await defaultCatalogDir());
  final expected = <String, String>{};
  for (final e in entries) {
    if (e.receiverType.isNotEmpty) expected[e.id] = e.receiverType;
  }
  final v = verifier ?? TypeVerifier(root);
  final lineStarts = <String, List<int>>{};
  final out = <Finding>[];
  try {
    for (final f in findings) {
      final type = f.kind == 'replaceable' ? expected[f.ruleId] : null;
      if (type == null) {
        out.add(f);
        continue;
      }
      final abs = p.normalize(p.join(root, f.file));
      final starts = lineStarts[abs] ??= _lineStarts(abs);
      bool? m;
      if (starts.isNotEmpty) {
        final a = _offset(starts, f.range.startLine, f.range.startCol);
        final b = _offset(starts, f.range.endLine, f.range.endCol);
        if (a != null && b != null && b >= a) {
          try {
            m = await v.receiverMatches(abs, a, b - a, type);
          } on Object catch (e) {
            onWarning?.call('Type check failed for ${f.file}: $e');
          }
        }
      }
      if (m == false) continue;
      out.add(
        m == true
            ? _with(
                f,
                confidence:
                    f.confidence + 0.05 > 0.99 ? 0.99 : f.confidence + 0.05,
              )
            : _unresolved(f),
      );
    }
  } finally {
    for (final w in v.warnings) {
      onWarning?.call(w);
    }
    if (verifier == null) await v.dispose();
  }
  return out;
}

List<int> _lineStarts(String path) {
  try {
    final s = File(path).readAsStringSync();
    final r = <int>[0];
    for (var i = 0; i < s.length; i++) {
      if (s.codeUnitAt(i) == 10) r.add(i + 1);
    }
    return r;
  } on Object {
    return <int>[];
  }
}

int? _offset(List<int> starts, int line, int col) {
  if (line < 1 || line > starts.length) return null;
  return starts[line - 1] + col - 1;
}

Finding _unresolved(Finding f) {
  final fix = f.fix;
  if (fix == null || fix.safety != 'safe') return f;
  return _with(
    f,
    fix: Fix(safety: 'review', edits: fix.edits, addImports: fix.addImports),
  );
}

Finding _with(Finding f, {double? confidence, Fix? fix}) => Finding(
      kind: f.kind,
      ruleId: f.ruleId,
      file: f.file,
      range: f.range,
      severity: f.severity,
      message: f.message,
      snippet: f.snippet,
      hash: f.hash,
      fix: fix ?? f.fix,
      related: f.related,
      confidence: confidence ?? f.confidence,
      // Type verification adjusts confidence/fix only; the reason stays.
      why: f.why,
    );
