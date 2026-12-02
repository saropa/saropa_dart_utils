/// Resolved-type verification of libmatch findings (see `--resolve` / auto-resolve).
///
/// A libmatch finding binds the util's receiver hole (`this`) to source text. When the
/// util member has a known receiver / extension-on type, the receiver expression inside
/// the finding range is checked with [TypeVerifier]: a provable mismatch drops the
/// finding (the same rule the catalog findings follow); unknown stays unchanged.
library;

import 'dart:io';

import 'package:path/path.dart' as p;

import '../libmatch/util_index.dart';
import 'type_verifier.dart';
import '../json_access.dart'; // jsonReq/jsonOpt: lint-clean JSON reads

/// Returns the findings (JSON maps) that survive the receiver-type check.
Future<List<Map<String, dynamic>>> verifyLibFindings(
  List<Map<String, dynamic>> findings,
  String root,
  UtilIndex index, {
  TypeVerifier? verifier,
  void Function(String message)? onWarning,
}) async {
  final recvOf = <String, String>{
    for (final m in index.members)
      if (m.receiverType.isNotEmpty) m.id: m.receiverType,
  };
  final candidates = <Map<String, dynamic>>[
    for (final f in findings)
      if (_expected(f, recvOf) != null) f,
  ];
  if (candidates.isEmpty) return findings;
  final v = verifier ?? TypeVerifier(root);
  final drop = <Map<String, dynamic>>{};
  final sources = <String, String?>{};
  try {
    for (final f in candidates) {
      final expected = _expected(f, recvOf)!;
      final ev = jsonReq<Map>(f, 'libmatch');
      final text =
          ((jsonOpt<Map>(ev, 'bindings'))?['this'] as String?)?.trim() ?? '';
      if (text.isEmpty) continue;
      final rel = '${f['file']}';
      final abs = p.normalize(p.join(root, rel));
      final src = sources.putIfAbsent(abs, () {
        try {
          return File(abs).readAsStringSync();
        } on Object {
          return null;
        }
      });
      if (src == null) continue;
      final r = jsonReq<Map>(f, 'range');
      final starts = _lineStarts(src);
      final a = _offset(
        starts,
        jsonReq<int>(r, 'startLine'),
        jsonReq<int>(r, 'startCol'),
        src.length,
      );
      final b = _offset(
        starts,
        jsonReq<int>(r, 'endLine'),
        jsonReq<int>(r, 'endCol'),
        src.length,
      );
      if (a == null || b == null || b < a) continue;
      final verdicts = <bool?>[];
      for (var at = src.indexOf(text, a);
          at >= 0 && at + text.length <= b;
          at = src.indexOf(text, at + 1)) {
        if (_isIdent(text) &&
            (_wordChar(src, at - 1) || _wordChar(src, at + text.length)))
          continue;
        try {
          verdicts.add(
            await v.expressionMatches(abs, at, text.length, expected),
          );
        } on Object catch (e) {
          onWarning?.call('Type check failed for $rel: $e');
          verdicts.add(null);
        }
      }
      if (verdicts.isNotEmpty && verdicts.every((e) => e == false)) drop.add(f);
    }
  } finally {
    for (final w in v.warnings) {
      onWarning?.call(w);
    }
    if (verifier == null) await v.dispose();
  }
  return drop.isEmpty
      ? findings
      : <Map<String, dynamic>>[
          for (final f in findings)
            if (!drop.contains(f)) f,
        ];
}

String? _expected(Map<String, dynamic> f, Map<String, String> recvOf) {
  final ev = f['libmatch'];
  if (ev is! Map) return null;
  final t = recvOf['${ev['memberId']}'];
  if (t == null || ((jsonOpt<Map>(ev, 'bindings'))?['this'] == null))
    return null;
  return t;
}

bool _isIdent(String s) => RegExp(r'^[A-Za-z_$][\w$]*$').hasMatch(s);

bool _wordChar(String s, int i) {
  if (i < 0 || i >= s.length) return false;
  return RegExp(r'[\w$.]').hasMatch(s[i]);
}

List<int> _lineStarts(String s) {
  final out = <int>[0];
  for (var i = 0; i < s.length; i++) {
    if (s.codeUnitAt(i) == 10) out.add(i + 1);
  }
  return out;
}

int? _offset(List<int> starts, int line, int col, int len) {
  if (line < 1 || line > starts.length) return null;
  final o = starts[line - 1] + col - 1;
  return o < 0 || o > len ? null : o;
}
