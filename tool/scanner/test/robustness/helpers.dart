import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:path/path.dart' as p;
import 'package:saropa_scan/saropa_scan.dart';

CatalogMatcher? _m;
List<CatalogEntry>? _cat;

Future<List<CatalogEntry>> catalog() async =>
    _cat ??= loadCatalog(await defaultCatalogDir());

Future<CatalogMatcher> matcher() async =>
    _m ??= CatalogMatcher(await catalog());

/// True when [src] parses without syntax errors.
bool parsesClean(String src) =>
    parseString(content: src, throwIfDiagnostics: false).errors.isEmpty;

/// Applies every finding's first edit to [src] (bottom-up, line/col are 1-based,
/// columns count UTF-16 units; line terminators LF/CRLF/CR).
String applyFixes(String src, List<Finding> fs) {
  final starts = <int>[0];
  for (var i = 0; i < src.length; i++) {
    final c = src.codeUnitAt(i);
    if (c == 10) {
      starts.add(i + 1);
    } else if (c == 13) {
      if (i + 1 < src.length && src.codeUnitAt(i + 1) == 10) i++;
      starts.add(i + 1);
    }
  }
  int off(int l, int c) => starts[l - 1] + c - 1;
  final edits = <(int, int, String)>[];
  for (final f in fs) {
    final fx = f.fix;
    if (fx == null) continue;
    for (final e in fx.edits) {
      edits.add((
        off(e.range.startLine, e.range.startCol),
        off(e.range.endLine, e.range.endCol),
        e.newText,
      ));
    }
  }
  edits.sort((a, b) => b.$1.compareTo(a.$1));
  var out = src;
  for (final e in edits) {
    out = out.replaceRange(e.$1, e.$2, e.$3);
  }
  return out;
}

Directory mkTmp([String n = 'rob']) =>
    Directory.systemTemp.createTempSync('saropa_$n');

File writeFile(Directory d, String rel, Object content) {
  final f = File(p.join(d.path, rel))..parent.createSync(recursive: true);
  if (content is List<int>) {
    f.writeAsBytesSync(content);
  } else {
    f.writeAsStringSync(content as String);
  }
  return f;
}

String findingsJson(List<Finding> fs) =>
    const JsonEncoder.withIndent(' ').convert([for (final f in fs) f.toJson()]);

/// Project dir with a minimal pubspec so findProjectRoot stays inside it.
Directory mkProject([String n = 'proj']) {
  final d = mkTmp(n);
  writeFile(
    d,
    'pubspec.yaml',
    'name: t\nenvironment:\n  sdk: ">=3.5.0 <4.0.0"\n',
  );
  return d;
}

const String hit = 's[0].toUpperCase() + s.substring(1)'; // string.capitalize
const String hitFn = 'String c(String s) => $hit;\n';

/// Known-bug tests are skipped unless `ROB_BUGS=1` (run them to see the failures).
String? bug(String description) =>
    Platform.environment['ROB_BUGS'] == '1' ? null : description;
