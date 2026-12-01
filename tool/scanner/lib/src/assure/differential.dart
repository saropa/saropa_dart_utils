/// L4: differential testing hook over the sandboxed verify harness. Never runs
/// unless `AssureRequest.allowExec` is true.
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../verify/exec_sandbox.dart';
import '../verify/samples.dart';
import 'assure_types.dart';
import 'ast_util.dart';

const int _maxCases = 200;

/// Default runner: lifts original and replacement (expressions only) into two
/// probe functions over the free variables and compares value/exception type.
Future<DifferentialOutcome> defaultDifferentialRunner(AssureRequest req) async {
  final WrappedSnippet o = wrapSnippet(req.original);
  final WrappedSnippet r = wrapSnippet(req.replacement);
  if (o.hasErrors || r.hasErrors || !o.isExpression || !r.isExpression) {
    return const DifferentialOutcome(cases: 0, mismatches: 0, note: 'only expression-to-expression replacements are probed');
  }
  final Set<String> locals = declaredNames(o.unit);
  final Set<String> free = <String>{...identifiersIn(o.expression!), ...identifiersIn(r.expression!)}
    ..removeAll(locals)
    ..removeWhere((String n) => n.isEmpty || n[0] == n[0].toUpperCase() || const <String>{'null', 'true', 'false'}.contains(n));
  final List<String> names = free.toList()..sort();
  final List<List<String>> pools = <List<String>>[];
  for (final String n in names) {
    final String? t = req.freeVarTypes[n];
    final List<String>? s = t == null ? null : samplesFor(t);
    if (t == null || s == null) return DifferentialOutcome(cases: 0, mismatches: 0, note: 'no type/samples for free variable `$n`');
    pools.add(s);
  }
  final String params = <String>[for (final String n in names) '${req.freeVarTypes[n]} $n'].join(', ');
  final StringBuffer cases = StringBuffer();
  var count = 0;
  void gen(int i, List<String> cur) {
    if (count >= _maxCases) return;
    if (i == pools.length) {
      cases.writeln('  _cmp(${cur.isEmpty ? '' : '() => '}${cur.isEmpty ? '' : 'null'}${cur.isEmpty ? '' : ''}');
      count++;
      return;
    }
    for (final String s in pools[i]) {
      gen(i + 1, <String>[...cur, s]);
    }
  }

  gen(0, <String>[]);
  // Build call lists directly.
  final List<List<String>> combos = <List<String>>[<String>[]];
  for (final List<String> pool in pools) {
    final List<List<String>> next = <List<String>>[];
    for (final List<String> c in combos) {
      for (final String s in pool) {
        next.add(<String>[...c, s]);
        if (next.length >= _maxCases) break;
      }
      if (next.length >= _maxCases) break;
    }
    combos
      ..clear()
      ..addAll(next);
  }
  final String nonce = newNonce();
  final String imports = <String>[
    "import 'dart:convert';",
    "import 'dart:math';",
    if (req.importUri != null) "import '${requireAllowedImport(req.importUri!)}';",
  ].join('\n');
  final StringBuffer src = StringBuffer()
    ..writeln(imports)
    ..writeln(sharedProbe)
    ..writeln('Object? _orig($params) => ${o.expression!.toSource()};')
    ..writeln('Object? _repl($params) => ${r.expression!.toSource()};')
    ..writeln('void main() {')
    ..writeln('  var n = 0, bad = 0; String? first;');
  for (final List<String> c in combos) {
    final String args = c.join(', ');
    src.writeln("  { n++; final a = _show(() => _orig($args)); final b = _show(() => _repl($args)); if (a != b) { bad++; first ??= 'args=(${commentSafe(args).replaceAll("'", r"\'").replaceAll(r'$', r'\$')}) orig=\$a repl=\$b'; } }");
  }
  src.writeln("  print('@@L4@@$nonce' + jsonEncode({'cases': n, 'bad': bad, 'first': first}));");
  src.writeln('}');
  final Directory work = freshTempDir('assure_l4_');
  try {
    final File f = File(p.join(work.path, 'probe.dart'))..writeAsStringSync(src.toString());
    final String pkgs = p.join(req.projectRoot ?? '.', '.dart_tool', 'package_config.json');
    final SandboxResult res = await runSandboxed(
      Platform.resolvedExecutable,
      <String>['run', if (File(pkgs).existsSync()) '--packages=$pkgs', f.path],
      workingDirectory: work.path,
      timeout: req.layerTimeout,
      extraEnv: _pubEnv(),
    );
    if (res.killed) return DifferentialOutcome(cases: 0, mismatches: 0, note: 'probe ${res.timedOut ? 'timed out' : 'exceeded output'}');
    for (final String line in const LineSplitter().convert(res.stdout)) {
      if (line.startsWith('@@L4@@$nonce')) {
        final Map<String, dynamic> j = jsonDecode(line.substring('@@L4@@'.length + nonce.length)) as Map<String, dynamic>;
        return DifferentialOutcome(cases: j['cases'] as int, mismatches: j['bad'] as int, counterexample: j['first'] as String?);
      }
    }
    return DifferentialOutcome(cases: 0, mismatches: 0, note: 'probe did not compile or run: ${res.stderr.split('\n').take(3).join(' ')}');
  } finally {
    try {
      work.deleteSync(recursive: true);
    } on Object catch (_) {}
  }
}

Map<String, String> _pubEnv() {
  final String? home = Platform.environment['HOME'];
  final String? cache = Platform.environment['PUB_CACHE'] ?? (home == null ? null : p.join(home, '.pub-cache'));
  return <String, String>{if (cache != null) 'PUB_CACHE': cache};
}

/// Shared helpers inside the probe (value + runtime type + thrown type).
const String sharedProbe = r'''
String _norm(Object? v) {
  if (v == null) return 'null';
  if (v is String) return 'String:${jsonEncode(v)}';
  if (v is int) return 'int:$v';
  if (v is double) return 'double:$v';
  if (v is bool) return 'bool:$v';
  if (v is Map) return 'Map:{${v.entries.map((e) => '${_norm(e.key)}=>${_norm(e.value)}').join(',')}}';
  if (v is Iterable) return 'Seq:[${v.map(_norm).join(',')}]';
  return '${v.runtimeType}:$v';
}

String _show(Object? Function() f) {
  try {
    return _norm(f());
  } on Object catch (e) {
    return 'THROWS:${e.runtimeType}';
  }
}
''';
