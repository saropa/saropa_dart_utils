/// L5: project tests as an oracle. Selects tests that reference the changed
/// file/symbol and (opt-in) runs them before/after in a temp COPY.
library;

import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:path/path.dart' as p;

import '../json_access.dart'; // jsonReq: lint-clean map reads
import '../verify/exec_sandbox.dart';
import 'assure_types.dart';
import 'typecheck.dart' show applyEdit;

/// Name of the declaration enclosing [start] (function/method), or null.
String? enclosingSymbol(String source, int start) {
  final CompilationUnit u = parseString(
    content: source,
    throwIfDiagnostics: false,
  ).unit;
  String? name;
  void walk(AstNode n) {
    if (n.offset > start || n.end <= start) return;
    if (n is FunctionDeclaration) name = n.name.lexeme;
    if (n is MethodDeclaration) name = n.name.lexeme;
    for (final c in n.childEntities) {
      if (c is AstNode) walk(c);
    }
  }

  walk(u);
  return name;
}

/// Test files under `<root>/test` that import or mention the changed file/symbol.
List<String> selectTests(String root, String filePath, String? symbol) {
  final Directory td = Directory(p.join(root, 'test'));
  if (!td.existsSync()) return const <String>[];
  final String rel = p.relative(filePath, from: root);
  final String base = p.basename(filePath);
  final String libRel = rel.startsWith('lib${p.separator}')
      ? p.posix.joinAll(p.split(rel).skip(1))
      : rel;
  final List<String> out = <String>[];
  for (final FileSystemEntity f in td.listSync(
    recursive: true,
    followLinks: false,
  )) {
    if (f is! File || !f.path.endsWith('_test.dart')) continue;
    final String t = f.readAsStringSync();
    if (t.contains(libRel) ||
        t.contains(base) ||
        (symbol != null &&
            symbol.length > 3 &&
            RegExp('\\b${RegExp.escape(symbol)}\\b').hasMatch(t))) {
      out.add(p.relative(f.path, from: root));
    }
  }
  out.sort();
  return out;
}

bool _skipCopy(String rel) {
  final List<String> parts = p.split(rel);
  return parts.first == '.git' ||
      parts.first == 'build' ||
      parts.first == 'node_modules' ||
      parts.first == 'coverage';
}

void _copyTree(Directory from, Directory to) {
  for (final FileSystemEntity e in from.listSync(
    recursive: true,
    followLinks: false,
  )) {
    final String rel = p.relative(e.path, from: from.path);
    if (_skipCopy(rel)) continue;
    if (e is Directory) {
      Directory(p.join(to.path, rel)).createSync(recursive: true);
    } else if (e is File) {
      File(p.join(to.path, rel))
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync(e.readAsBytesSync());
    }
  }
}

/// Failing test names parsed from `dart test -r json` output; null on timeout.
Future<Set<String>?> _runTests(
  String dir,
  List<String> files,
  Duration timeout,
) async {
  final String? cache = pubCachePath();
  final SandboxResult r = await runSandboxed(
    Platform.resolvedExecutable,
    <String>['test', '-r', 'json', ...files],
    workingDirectory: dir,
    timeout: timeout,
    maxOutputBytes: 8 << 20,
    extraEnv: <String, String>{if (cache != null) 'PUB_CACHE': cache},
  );
  if (r.killed) return null;
  final Map<int, String> names = <int, String>{};
  final Set<String> failed = <String>{};
  for (final String line in const LineSplitter().convert(r.stdout)) {
    try {
      final Object? j = jsonDecode(line);
      if (j is! Map) continue;
      if (j['type'] == 'testStart') {
        final Map<dynamic, dynamic> t = jsonReq<Map<dynamic, dynamic>>(j, 'test');
        names[jsonReq<int>(t, 'id')] = jsonReq<String>(t, 'name');
      } else if (j['type'] == 'testDone' &&
          j['hidden'] != true &&
          j['skipped'] != true &&
          j['result'] != 'success') {
        failed.add(names[jsonReq<int>(j, 'testID')] ?? '#${j['testID']}');
      } else if (j['type'] == 'error' && names[jsonReq<int>(j, 'testID')] == null) {
        failed.add('<load error>');
      }
    } on Object catch (_) {}
  }
  if (r.exitCode != 0 && failed.isEmpty)
    failed.add('<non-zero exit ${r.exitCode}>');
  return failed;
}

/// Default L5 runner. Callers gate it on `runProjectTests`.
Future<TestOutcome> defaultTestRunner(AssureRequest req) async {
  final String? root = req.projectRoot;
  final String? file = req.filePath;
  if (root == null || file == null)
    return const TestOutcome(
      selected: <String>[],
      baselineFailures: <String>[],
      newFailures: <String>[],
      covered: false,
      note: 'no projectRoot/filePath',
    );
  final String absRoot = p.normalize(p.absolute(root));
  final String absFile = p.normalize(p.absolute(file));
  final String? sym = enclosingSymbol(req.source, req.start);
  final List<String> sel = selectTests(absRoot, absFile, sym);
  if (sel.isEmpty)
    return const TestOutcome(
      selected: <String>[],
      baselineFailures: <String>[],
      newFailures: <String>[],
      covered: false,
      note: 'no test references the changed file or symbol',
    );
  final bool covered =
      sym != null &&
      sel.any(
        (String t) =>
            RegExp('\\b${RegExp.escape(sym)}\\b')
                .hasMatch(File(p.join(absRoot, t)).readAsStringSync()),
      );
  final Directory tmp = Directory.systemTemp.createTempSync('assure_l5_');
  try {
    _copyTree(Directory(absRoot), tmp);
    final Set<String>? b1 = await _runTests(tmp.path, sel, req.layerTimeout);
    if (b1 == null)
      return TestOutcome(
        selected: sel,
        baselineFailures: const <String>[],
        newFailures: const <String>[],
        covered: covered,
        timedOut: true,
        note: 'baseline timed out',
      );
    final Set<String>? b2 = await _runTests(tmp.path, sel, req.layerTimeout);
    final Set<String> flaky = b2 == null
        ? <String>{}
        : <String>{...b1.difference(b2), ...b2.difference(b1)};
    final File target = File(
      p.join(tmp.path, p.relative(absFile, from: absRoot)),
    );
    target.writeAsStringSync(applyEdit(req));
    final Set<String>? after = await _runTests(tmp.path, sel, req.layerTimeout);
    if (after == null)
      return TestOutcome(
        selected: sel,
        baselineFailures: b1.toList(),
        newFailures: const <String>[],
        covered: covered,
        flaky: flaky.toList(),
        timedOut: true,
        note: 'rewritten run timed out',
      );
    final List<String> newly = after.difference(b1).difference(flaky).toList()
      ..sort();
    return TestOutcome(
      selected: sel,
      baselineFailures: b1.toList(),
      newFailures: newly,
      covered: covered,
      flaky: flaky.toList(),
    );
  } finally {
    try {
      tmp.deleteSync(recursive: true);
    } on Object catch (_) {}
  }
}
