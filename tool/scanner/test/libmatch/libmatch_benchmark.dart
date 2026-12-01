/// Recall / precision benchmark for library clone matching.
///
/// Run: `dart run test/libmatch/libmatch_benchmark.dart [--lib ../../lib] [--n 100] [--decoys lib/src]`
///
/// For ~N real util members it writes a mutated "project" version (params and
/// locals renamed, reformatted / commented, wrapped in a local helper), runs
/// `LibMatcher` and checks that the intended util is found with the exact call.
/// Extra variants measure literal-changed and missing-guard detection, and the
/// scanner's own sources serve as unrelated decoy code.
library;

import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:saropa_scan/src/libmatch/lib_matcher.dart';
import 'package:saropa_scan/src/libmatch/options.dart';
import 'package:saropa_scan/src/libmatch/util_index.dart';
import 'package:saropa_scan/src/libmatch/util_index_builder.dart';
import 'package:saropa_scan/src/libmatch/util_model.dart';

class Sample {
  Sample(this.member, this.source, this.expectedCall, this.kind);
  final UtilMember member;
  final String source;
  final String expectedCall;
  final String kind;
}

String _norm(String s) => s.replaceAll(RegExp(r'\s+'), '');

class _Rn extends RecursiveAstVisitor<void> {
  _Rn(this.map, this.edits);
  final Map<String, String> map;
  final List<(int, int, String)> edits;

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    final par = node.parent;
    if (par is PrefixedIdentifier && par.identifier == node) return;
    if (par is PropertyAccess && par.propertyName == node) return;
    if (par is MethodInvocation &&
        par.methodName == node &&
        (par.target != null || par.isCascaded))
      return;
    if (par is Label || par is Annotation || par is ConstructorName) return;
    final r = map[node.name];
    if (r == null) return;
    if (par is InterpolationExpression &&
        par.leftBracket.type == TokenType.STRING_INTERPOLATION_IDENTIFIER) {
      edits.add((par.offset, par.end, '\${$r}'));
    } else {
      edits.add((node.offset, node.end, r));
    }
  }

  void decl(Token t) {
    final r = map[t.lexeme];
    if (r != null) edits.add((t.offset, t.end, r));
  }

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    decl(node.name);
    super.visitVariableDeclaration(node);
  }

  @override
  void visitDeclaredIdentifier(DeclaredIdentifier node) {
    decl(node.name);
    super.visitDeclaredIdentifier(node);
  }

  @override
  void visitSimpleFormalParameter(SimpleFormalParameter node) {
    final n = node.name;
    if (n != null) decl(n);
    super.visitSimpleFormalParameter(node);
  }
}

class _FirstInt extends RecursiveAstVisitor<void> {
  IntegerLiteral? node;
  @override
  void visitIntegerLiteral(IntegerLiteral n) {
    node ??= n;
  }
}

class _Decl extends RecursiveAstVisitor<void> {
  final Set<String> names = <String>{};
  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    names.add(node.name.lexeme);
    super.visitVariableDeclaration(node);
  }

  @override
  void visitDeclaredIdentifier(DeclaredIdentifier node) {
    names.add(node.name.lexeme);
    super.visitDeclaredIdentifier(node);
  }

  @override
  void visitSimpleFormalParameter(SimpleFormalParameter node) {
    final n = node.name;
    if (n != null) names.add(n.lexeme);
    super.visitSimpleFormalParameter(node);
  }
}

/// Renames receiver, parameters and locals of [m]'s body; null when unusable.
({String body, List<String> argNames, String recvName})? renameBody(
  UtilMember m, {
  String prefix = '',
}) {
  final names = m.bodyNames;
  final header = 'dynamic __t(${names.map((n) => 'dynamic $n').join(', ')}) ';
  final src = m.bodyIsExpr ? '$header=> ${m.body};' : '$header${m.body}';
  final r = parseString(content: src, throwIfDiagnostics: false);
  if (r.errors.isNotEmpty) return null;
  final fn = r.unit.declarations.first as FunctionDeclaration;
  final b = fn.functionExpression.body;
  final AstNode node = b is ExpressionFunctionBody ? b.expression : b;
  final d = _Decl();
  node.accept(d);
  final map = <String, String>{};
  var i = 0;
  var li = 0;
  for (final n in names) {
    map[n] = n == '__recv' ? '${prefix}input' : '${prefix}arg${i++}';
  }
  for (final n in d.names) {
    if (!map.containsKey(n)) map[n] = '${prefix}tmp${li++}';
  }
  final edits = <(int, int, String)>[];
  node.accept(_Rn(map, edits));
  edits.sort((a, c) => c.$1.compareTo(a.$1));
  var text = src.substring(node.offset, node.end);
  for (final e in edits) {
    text = text.replaceRange(e.$1 - node.offset, e.$2 - node.offset, e.$3);
  }
  return (
    body: text,
    argNames: <String>[
      for (final n in m.bodyNames.skip(m.hasReceiver ? 1 : 0)) map[n]!,
    ],
    recvName: m.hasReceiver ? map['__recv']! : '',
  );
}

String expectedCallOf(UtilMember m, List<String> args, String recv) {
  final pos = <String>[];
  final named = <String>[];
  for (var i = 0; i < m.params.length; i++) {
    if (m.params[i].named) {
      named.add('${m.params[i].name}: ${args[i]}');
    } else {
      pos.add(args[i]);
    }
  }
  final a = <String>[...pos, ...named].join(', ');
  switch (m.kind) {
    case UtilKind.getter:
      return '$recv.${m.name}';
    case UtilKind.method:
      return '$recv.${m.name}($a)';
    case UtilKind.staticMethod:
      return '${m.container}.${m.name}($a)';
    case UtilKind.function:
      return '${m.name}($a)';
  }
}

String _reformat(String body, bool block) {
  var s = body.replaceAll('\r', '');
  if (block) {
    s = s.replaceFirst('{', '{ // copied from somewhere\n');
  } else {
    s = '/* local copy */ $s';
  }
  return s.split('\n').map((l) => '\t\t$l').join('\r\n');
}

Sample? makeSample(UtilMember m, int n, String variant) {
  final rb = renameBody(m);
  if (rb == null) return null;
  final params = <String>[
    if (m.hasReceiver)
      '${m.receiverType.isEmpty ? 'dynamic' : m.receiverType} ${rb.recvName}',
    for (var i = 0; i < m.params.length; i++)
      '${m.params[i].type} ${rb.argNames[i]}',
  ];
  var body = rb.body;
  var lit = false;
  if (variant == 'literal') {
    final lr = parseString(
      content:
          'dynamic f() ${m.bodyIsExpr ? '=> ' : ''}$body${m.bodyIsExpr ? ';' : ''}',
      throwIfDiagnostics: false,
    );
    final v = _FirstInt();
    lr.unit.accept(v);
    final lit0 = v.node;
    if (lit0 == null) return null;
    final off = 'dynamic f() ${m.bodyIsExpr ? '=> ' : ''}'.length;
    body = body.replaceRange(
      lit0.offset - off,
      lit0.end - off,
      '${(lit0.value ?? 1) + 37}',
    );
    lit = true;
  }
  if (variant == 'guard') {
    if (m.bodyIsExpr) return null;
    final g = RegExp(r'^\{\s*if \([^{}]*?\)\s*\{\s*return [^;{}]*;\s*\}\s*')
        .firstMatch(body);
    if (g == null) return null;
    body = '{ ${body.substring(g.end)}';
  }
  final reform = variant == 'reformat';
  final String fn;
  if (m.bodyIsExpr) {
    if (variant == 'block') {
      fn =
          'dynamic helper$n(${params.join(', ')}) {\n  return ${rb.body};\n}\n';
    } else {
      final e = reform ? _reformat(body, false) : body;
      fn = 'dynamic helper$n(${params.join(', ')}) =>\n    $e;\n';
    }
  } else {
    final e = reform ? _reformat(body, true) : body;
    fn = 'dynamic helper$n(${params.join(', ')}) $e\n';
  }
  final call = expectedCallOf(m, rb.argNames, rb.recvName);
  return Sample(
    m,
    fn,
    m.bodyIsExpr ? call : 'return $call;',
    lit ? 'literal' : variant,
  );
}

void main(List<String> args) {
  String lib = '../../lib';
  var n = 100;
  var decoys = 'lib/src';
  for (var i = 0; i < args.length; i++) {
    if (args[i] == '--lib') lib = args[++i];
    if (args[i] == '--n') n = int.parse(args[++i]);
    if (args[i] == '--decoys') decoys = args[++i];
  }
  final sw = Stopwatch()..start();
  final data = LibIndexBuilder().build(lib);
  final ix = UtilIndex(data);
  final o = const LibMatchOptions(allowFlutter: true);
  print(
    'index: ${data.members.length} members, ${ix.matchableCount} matchable, built in ${sw.elapsedMilliseconds} ms',
  );

  bool eligible(UtilMember m) {
    if (!m.matchable || m.deprecated || m.tokens.length < o.minBodyTokens)
      return false;
    if (m.tokens.length > 300) return false;
    final used = <int>{...m.holeOfToken.where((h) => h >= 0)};
    for (var k = 0; k < m.holeNames.length; k++) {
      if (!used.contains(k)) return false;
    }
    return true;
  }

  final el = <int>[
    for (var i = 0; i < data.members.length; i++)
      if (eligible(data.members[i])) i,
  ];
  final retr = el.where((i) => ix.anchors(o, i) >= 2).toList();
  print(
    'eligible (all params used): ${el.length}; retrievable (>=2 anchors): ${retr.length}',
  );
  final stride = (retr.length / n).ceil().clamp(1, 1 << 20);
  final picked = <int>[for (var i = 0; i < retr.length; i += stride) retr[i]];
  print('sample: ${picked.length} members (stride $stride)');

  final matcher = LibMatcher(ix, options: o);
  final report =
      <
        String,
        List<int>
      >{}; // variant -> [total, found, correctCall, safe, extraSafe]
  final misses = <String>[];
  var selfContained = 0;
  var scFound = 0;
  for (final variant in <String>[
    'plain',
    'reformat',
    'block',
    'literal',
    'guard',
  ]) {
    final stat = report.putIfAbsent(variant, () => <int>[0, 0, 0, 0, 0, 0]);
    var idx = 0;
    for (final mi in picked) {
      final m = data.members[mi];
      if (variant == 'literal' &&
          (m.tokens.length < o.minLiteralTokens || ix.informative(mi) < 3))
        continue;
      if (variant == 'guard' &&
          (m.tokens.length < 40 || ix.informative(mi) < 4))
        continue;
      final s = makeSample(
        m,
        idx++,
        variant == 'literal' ? 'literal' : variant,
      );
      if (s == null) continue;
      stat[0]++;
      final res = matcher.matchSource(
        'lib/sample_${variant}_$idx.dart',
        s.source,
      );
      final mine = res.findings
          .where(
            (f) =>
                f.member.id == m.id ||
                f.member.tokens.join(' ') == m.tokens.join(' '),
          )
          .toList();
      final others = res.findings.where((f) => !mine.contains(f)).toList();
      stat[5] += others.length;
      if (mine.isEmpty) {
        if (variant == 'plain' || variant == 'reformat' || variant == 'block') {
          misses.add(
            '$variant ${m.id}: ${res.rejects.map((r) => r.reason).join('|')} ${res.findings.map((f) => f.ruleId).join(',')}',
          );
        }
        continue;
      }
      stat[1]++;
      final f = mine.first;
      final okCall =
          f.replacement != null &&
          _norm(f.replacement!) == _norm(s.expectedCall);
      if (okCall) stat[2]++;
      if (f.safety == 'safe') stat[3]++;
      if (variant == 'plain' &&
          !m.body.contains('_') &&
          !m.body.contains('StringExtensions')) {
        selfContained++;
        if (okCall && f.safety == 'safe') scFound++;
      }
      if (variant == 'plain' && !okCall && f.safety == 'safe') stat[4]++;
    }
  }
  print(
    '\nvariant   total found(%) correct-call(%) safe  safe-but-wrong  other-findings',
  );
  report.forEach((v, s) {
    final t = s[0] == 0 ? 1 : s[0];
    print(
      '${v.padRight(9)} ${s[0].toString().padLeft(5)} ${s[1].toString().padLeft(5)} (${(100 * s[1] / t).toStringAsFixed(0)}%)  '
      '${s[2].toString().padLeft(5)} (${(100 * s[2] / t).toStringAsFixed(0)}%)  ${s[3].toString().padLeft(4)}  ${s[4].toString().padLeft(4)}  ${s[5].toString().padLeft(4)}',
    );
  });
  print(
    'self-contained (no private/lib-helper refs) plain: $selfContained, recovered safe+correct: $scFound',
  );
  for (final x in misses.take(25)) {
    print('MISS $x');
  }

  // Decoys: unrelated real code.
  final dir = Directory(decoys);
  var files = 0;
  var findings = 0;
  final bad = <String>[];
  if (dir.existsSync()) {
    for (final e in dir.listSync(recursive: true)) {
      if (e is! File || !e.path.endsWith('.dart')) continue;
      if (e.path.contains('/libmatch/')) continue;
      files++;
      final r = matcher.matchSource(e.path, e.readAsStringSync());
      for (final f in r.findings) {
        findings++;
        bad.add(
          '${f.rel}:${f.startLine} ${f.ruleId} ${f.tier.name} ${f.safety}',
        );
      }
    }
  }
  print('\nDECOYS: $files unrelated files -> $findings findings');
  for (final b in bad.take(30)) {
    print('  $b');
  }
  print(
    const JsonEncoder().convert(<String, dynamic>{
      'stats': matcher.stats.rejected,
      'unify': matcher.stats.unifyCalls,
    }),
  );
  print('total ${sw.elapsedMilliseconds} ms');
}
