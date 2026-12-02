/// Experiments: (b) hit-rate of re-implemented util members, scaling probes.
library;

import 'dart:io';
import 'dart:math';

import 'package:analyzer/dart/analysis/features.dart';
import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';

import 'ulf_corpus.dart';
import 'ulf_hasher.dart';
import 'ulf_index.dart';
import 'ulf_options.dart';

class _Edit {
  _Edit(this.start, this.end, this.text);
  final int start, end;
  final String text;
}

class _Extract {
  _Extract(this.body, this.isExpr, this.params, this.isExt);
  final String body;
  final bool isExpr;
  final List<String> params;
  final bool isExt;
  final List<_Edit> rename =
      <_Edit>[]; // declared-variable renames (offsets relative to body)
  final List<_Edit> recv = <_Edit>[]; // this / implicit-this -> recv
  final List<_Edit> lits = <_Edit>[];
  final List<_Edit> names = <_Edit>[];
  final Set<String> declared = <String>{};
  String modifier = '';
}

class _Collect extends RecursiveAstVisitor<void> {
  _Collect(this.x, this.base, this.isExt, this.declared);
  final _Extract x;
  final int base;
  final bool isExt;
  final Set<String> declared;
  final List<SimpleIdentifier> idents = <SimpleIdentifier>[];

  void _decl(String n, int off) {
    declared.add(n);
    x.rename.add(_Edit(off - base, off - base + n.length, n));
  }

  @override
  void visitVariableDeclaration(VariableDeclaration n) {
    _decl(n.name.lexeme, n.name.offset);
    super.visitVariableDeclaration(n);
  }

  @override
  void visitSimpleFormalParameter(SimpleFormalParameter n) {
    if (n.name != null) _decl(n.name!.lexeme, n.name!.offset);
    super.visitSimpleFormalParameter(n);
  }

  @override
  void visitDeclaredVariablePattern(DeclaredVariablePattern n) {
    _decl(n.name.lexeme, n.name.offset);
    super.visitDeclaredVariablePattern(n);
  }

  @override
  void visitDeclaredIdentifier(DeclaredIdentifier n) {
    _decl(n.name.lexeme, n.name.offset);
    super.visitDeclaredIdentifier(n);
  }

  @override
  void visitCatchClauseParameter(CatchClauseParameter n) {
    _decl(n.name.lexeme, n.name.offset);
    super.visitCatchClauseParameter(n);
  }

  @override
  void visitThisExpression(ThisExpression n) {
    x.recv.add(_Edit(n.offset - base, n.end - base, 'RECV'));
    super.visitThisExpression(n);
  }

  @override
  void visitSimpleIdentifier(SimpleIdentifier n) {
    idents.add(n);
    super.visitSimpleIdentifier(n);
  }

  @override
  void visitIntegerLiteral(IntegerLiteral n) {
    x.lits.add(_Edit(n.offset - base, n.end - base, '${n.literal.lexeme}7'));
  }

  @override
  void visitDoubleLiteral(DoubleLiteral n) {
    x.lits.add(_Edit(n.offset - base, n.end - base, '${n.literal.lexeme}7'));
  }

  @override
  void visitSimpleStringLiteral(SimpleStringLiteral n) {
    final lx = n.literal.lexeme;
    if (lx.length >= 2 && !n.isRaw && !n.isMultiline) {
      x.lits.add(
        _Edit(
          n.offset - base,
          n.end - base,
          '${lx.substring(0, lx.length - 1)}Q${lx[lx.length - 1]}',
        ),
      );
    }
  }
}

_Extract? _extract(String src, UlfMember m) {
  final res = parseString(
    content: src,
    throwIfDiagnostics: false,
    featureSet: FeatureSet.latestLanguageVersion(),
  );
  AstNode? found;
  FunctionBody? body;
  FormalParameterList? params;
  var isExt = false;
  for (final d in res.unit.declarations) {
    if (d is FunctionDeclaration &&
        d.name.lexeme == m.name &&
        d.functionExpression.body.offset <= m.bodyStart + 1) {
      final b = d.functionExpression.body;
      if (_bodyRange(b).$1 == m.bodyStart) {
        found = d;
        body = b;
        params = d.functionExpression.parameters;
      }
    } else if (d is NamedCompilationUnitMember || d is ExtensionDeclaration) {
      final members = d is ClassDeclaration
          ? d.members
          : d is ExtensionDeclaration
              ? d.members
              : d is MixinDeclaration
                  ? d.members
                  : d is EnumDeclaration
                      ? d.members
                      : const <ClassMember>[];
      for (final c in members) {
        if (c is MethodDeclaration &&
            c.name.lexeme == m.name &&
            _bodyRange(c.body).$1 == m.bodyStart) {
          found = c;
          body = c.body;
          params = c.parameters;
          isExt = d is ExtensionDeclaration && !c.isStatic;
        }
      }
    }
  }
  if (found == null || body == null) return null;
  final r = _bodyRange(body);
  final text = src.substring(r.$1, r.$2);
  final pn = <String>[
    if (params != null)
      for (final p in params.parameters) p.name?.lexeme ?? '_',
  ];
  final x = _Extract(text, body is ExpressionFunctionBody, pn, isExt);
  x.modifier = '${body.keyword?.lexeme ?? ''}${body.star?.lexeme ?? ''}';
  if (x.modifier.isEmpty && body.isAsynchronous) x.modifier = 'async';
  final declared = <String>{...pn};
  final col = _Collect(x, r.$1, isExt, declared);
  // parameters are declared outside the body: add as names (renamed by occurrence)
  body.accept(col);
  x.declared.addAll(declared);
  // identifier occurrences of declared names (not property/method names)
  for (final id in col.idents) {
    final p = id.parent;
    final isMember = (p is PrefixedIdentifier && identical(p.identifier, id)) ||
        (p is PropertyAccess && identical(p.propertyName, id)) ||
        (p is MethodInvocation &&
            identical(p.methodName, id) &&
            p.target != null) ||
        p is Label ||
        p is ConstructorName;
    if (isMember) {
      // property / method names for the L3 variant (skip uppercase = type-ish)
      if (id.name.isNotEmpty && id.name[0].toLowerCase() == id.name[0]) {
        x.names.add(_Edit(id.offset - r.$1, id.end - r.$1, '${id.name}Z'));
      }
      continue;
    }
    if (declared.contains(id.name)) {
      x.rename.add(_Edit(id.offset - r.$1, id.end - r.$1, id.name));
    } else if (isExt && !m.isStatic && _looksMember(id)) {
      x.recv.add(_Edit(id.offset - r.$1, id.end - r.$1, 'RECV.${id.name}'));
    } else if (p is MethodInvocation &&
        identical(p.methodName, id) &&
        p.target == null) {
      x.names.add(_Edit(id.offset - r.$1, id.end - r.$1, '${id.name}Z'));
    }
  }
  // unqualified calls in extensions on core members: `trim()` -> `RECV.trim()`
  if (isExt && !m.isStatic) {
    for (final id in col.idents) {
      final p = id.parent;
      if (p is MethodInvocation &&
          identical(p.methodName, id) &&
          p.target == null &&
          kCoreMembers.contains(id.name) &&
          !declared.contains(id.name)) {
        x.recv.add(_Edit(id.offset - r.$1, id.end - r.$1, 'RECV.${id.name}'));
        x.names.removeWhere((e) => e.start == id.offset - r.$1);
      }
    }
  }
  return x;
}

bool _looksMember(SimpleIdentifier id) {
  final s = id.name;
  if (s.isEmpty) return false;
  var i = 0;
  while (i < s.length && s[i] == '_') {
    i++;
  }
  if (i >= s.length) return false;
  final c = s.codeUnitAt(i);
  return c >= 0x61 &&
      c <= 0x7a &&
      !const <String>{
        'int',
        'double',
        'num',
        'bool',
        'dynamic',
        'void',
      }.contains(s) &&
      !(id.parent is MethodInvocation &&
          identical((id.parent as MethodInvocation).methodName, id));
}

(int, int) _bodyRange(FunctionBody b) => b is ExpressionFunctionBody
    ? (b.expression.offset, b.expression.end)
    : b is BlockFunctionBody
        ? (b.block.offset, b.block.end)
        : (-1, -1);

String _apply(String s, List<_Edit> edits, {String Function(_Edit)? text}) {
  final es = [...edits]..sort((a, b) => b.start.compareTo(a.start));
  var out = s;
  var lastStart = 1 << 30;
  for (final e in es) {
    if (e.end > lastStart) continue; // overlap: skip
    out = out.replaceRange(e.start, e.end, text != null ? text(e) : e.text);
    lastStart = e.start;
  }
  return out;
}

class HitRow {
  HitRow(this.member, this.variant, this.foundLevel, this.note);
  final String member;
  final String variant;
  final int foundLevel; // -1 = not found
  final String note;
}

/// (b) Sample [n] library members, re-implement each in four ways, and report
/// at which level the project code is recognised as the member.
String runHitBench(String libDir, {int n = 150, int seed = 7}) {
  final sw = Stopwatch()..start();
  final lib = UlfCorpus(const UlfOptions());
  lib.addRoot(libDir, lib: true);
  final t = lib.table;
  final cands = <UlfMember>[];
  for (final m in lib.hasher.members) {
    if (m.bodyNode < 0) continue;
    if (m.name.startsWith('_') || !(m.isStatic || m.isExtension)) continue;
    if (const <String>{
      'toString',
      'hashCode',
      '==',
      'noSuchMethod',
      'build',
    }.contains(m.name)) continue;
    var stateless = true;
    final off = t.fvOff[m.bodyNode];
    if (off >= 0) {
      for (var q = 0; q < t.fvCnt[m.bodyNode]; q++) {
        final nm = lib.hasher.nameOf(t.fvPool[off + 2 * q]);
        if (nm != 'this' && !m.params.contains(nm)) stateless = false;
      }
    }
    if (!stateless) continue;
    final tk = t.tokens[m.bodyNode];
    if (tk < 8 || tk > 150) continue;
    cands.add(m);
  }
  final rng = Random(seed);
  cands.shuffle(rng);
  final sample = cands.take(n).toList();
  // build the synthetic project (one file per variant)
  const variants = <String>[
    'A reformat',
    'B rename',
    'C +literals',
    'D +names',
  ];
  final files = List<StringBuffer>.generate(4, (_) => StringBuffer());
  final prefixes = <String>{};
  for (final m in sample) {
    final src = File(lib.files[m.file].path).readAsStringSync();
    for (final mm in RegExp(
      r"import\s+'([^']+)'\s+as\s+(\w+)",
    ).allMatches(src)) {
      prefixes.add("import '${mm.group(1)}' as ${mm.group(2)};");
    }
  }
  for (final f in files) {
    for (final i in prefixes) {
      f.writeln(i);
    }
  }
  final ranges = <(int, int, int, int)>[]; // memberIdx, variant, start, end
  final srcCache = <String, String>{};
  final skipped = <String>[];
  var made = 0;
  for (var mi = 0; mi < sample.length; mi++) {
    final m = sample[mi];
    final path = lib.files[m.file].path;
    final src = srcCache[path] ??= File(path).readAsStringSync();
    final x = _extract(src, m);
    if (x == null) {
      skipped.add('${m.label}: not re-extractable');
      continue;
    }
    made++;
    // rename map
    final rmap = <String, String>{};
    var k = 0;
    for (final p in x.params) {
      rmap.putIfAbsent(p, () => 'pv${mi}_${k++}');
    }
    for (final d in x.declared) {
      rmap.putIfAbsent(d, () => 'pv${mi}_${k++}');
    }
    for (var v = 0; v < 4; v++) {
      final edits = <_Edit>[
        ...x.recv.map(
          (e) => _Edit(
            e.start,
            e.end,
            e.text.replaceAll('RECV', v == 0 ? 'recv' : 'rcv$mi'),
          ),
        ),
        if (v >= 1)
          ...x.rename.map((e) => _Edit(e.start, e.end, rmap[e.text] ?? e.text)),
        if (v >= 2) ...x.lits,
        if (v >= 3) ...x.names,
      ];
      var body = _apply(x.body, edits);
      if (v == 0) {
        body = body
            .replaceAll(';', '; /* x */')
            .replaceAll('\n', ' \n   ')
            .replaceFirst('{', '{ /* re-implemented */ ');
      }
      final pnames = <String>[
        if (x.isExt) v == 0 ? 'recv' : 'rcv$mi',
        for (final p in x.params) v >= 1 ? (rmap[p] ?? p) : p,
      ];
      final sb = files[v];
      final head =
          'dynamic reimpl_${mi}_$v(${pnames.map((p) => 'dynamic $p').join(', ')}) ';
      final text = x.isExpr
          ? '$head${x.modifier} => $body;\n'
          : '$head${x.modifier} $body\n';
      final start = sb.length + head.length;
      sb.write(text);
      ranges.add((mi, v, start, sb.length));
    }
  }
  // index project files
  final joint = UlfCorpus(const UlfOptions());
  joint.addRoot(libDir, lib: true);
  final firstProjFile = joint.files.length;
  for (var v = 0; v < 4; v++) {
    joint.addFile('synthetic_$v.dart', files[v].toString());
  }
  final ix = UlfIndex(joint);
  // map members of the joint corpus by (label,bodyStart) to the sample
  final jointMember = <String, UlfMember>{
    for (final m in joint.hasher.members)
      '${m.file}:${m.bodyStart}:${m.name}': m,
  };
  final tt = joint.table;
  final rows = <HitRow>[];
  final amb = List<List<int>>.generate(4, (_) => <int>[]);
  final hist = List<List<int>>.generate(
    4,
    (_) => List<int>.filled(5, 0),
  ); // variant x (L0..L3, miss)
  for (final r in ranges) {
    final (mi, v, s, e) = r;
    final m0 = sample[mi];
    final m = jointMember['${m0.file}:${m0.bodyStart}:${m0.name}'];
    if (m == null) continue;
    final fileIdx = firstProjFile + v;
    final refs = <int>{m.bodyNode, m.retNode, m.seqNode}..remove(-1);
    var found = -1;
    var foundRef = -1;
    for (var l = 0; l < 4 && found < 0; l++) {
      final li = ix.levels[l];
      for (final ref in refs) {
        final b = li.slotOf[ref];
        for (final o in li.members(b)) {
          if (tt.file[o] == fileIdx &&
              tt.start[o] >= s &&
              tt.end[o] <= e &&
              tt.tokens[o] >= tt.tokens[ref] - 0) {
            found = l;
            foundRef = ref;
            break;
          }
        }
        if (found >= 0) break;
      }
    }
    hist[v][found < 0 ? 4 : found]++;
    if (found >= 0) {
      // ambiguity: other LIBRARY nodes sharing that hash at the level where it was found
      final lb = ix.levels[found].slotOf[foundRef];
      var other = 0;
      for (final o in ix.levels[found].members(lb)) {
        if (tt.isLib(o) && o != foundRef) other++;
      }
      amb[found].add(other);
    }
    rows.add(HitRow(m.label, variants[v], found, ''));
  }
  if (Platform.environment['ULF_DUMP'] != null) {
    final want = Platform.environment['ULF_DUMP']!;
    for (var v = 0; v < 2; v++) {
      stderr.writeln('--- variant $v file ---');
    }
    for (final r in ranges) {
      final (mi, v, s, e) = r;
      if (v == 1 && sample[mi].name == want) {
        stderr.writeln(
          'ORIG ${sample[mi].label}: ${File(lib.files[sample[mi].file].path).readAsStringSync().substring(sample[mi].bodyStart, sample[mi].bodyEnd)}',
        );
        stderr.writeln('VARIANT: ${files[v].toString().substring(s, e)}');
      }
    }
  }
  final sb = StringBuffer();
  sb.writeln(
    'hit-rate bench: lib members with body 8..150 tokens: ${cands.length}; sampled ${sample.length}, '
    're-implemented $made, not re-extractable ${skipped.length}; ${sw.elapsedMilliseconds}ms',
  );
  sb.writeln(
    'variant         found-at: L0   L1   L2   L3  | missed | found-total',
  );
  for (var v = 0; v < 4; v++) {
    final h = hist[v];
    final tot = h[0] + h[1] + h[2] + h[3] + h[4];
    sb.writeln(
      '${variants[v].padRight(15)}          ${h[0].toString().padLeft(3)}  ${h[1].toString().padLeft(3)}  '
      '${h[2].toString().padLeft(3)}  ${h[3].toString().padLeft(3)}  | ${h[4].toString().padLeft(5)}  | '
      '${h[0] + h[1] + h[2] + h[3]}/$tot (${tot == 0 ? 0 : ((h[0] + h[1] + h[2] + h[3]) * 100 / tot).round()}%)',
    );
  }
  sb.write(
    'ambiguity (other library nodes with the same hash at the level of the hit; median/mean/max over hits):',
  );
  for (var l = 0; l < 4; l++) {
    final a = amb[l]..sort();
    if (a.isEmpty) continue;
    sb.write(
      '  ${kLevelNames[l]}: ${a[a.length ~/ 2]}/${(a.fold<int>(0, (x, y) => x + y) / a.length).toStringAsFixed(1)}/${a.last} (n=${a.length})',
    );
  }
  sb.writeln();
  // list some misses of variant B (alpha-rename) to understand them
  final missB = rows
      .where((r) => r.variant == variants[1] && r.foundLevel < 0)
      .take(10)
      .map((r) => r.member)
      .toList();
  if (missB.isNotEmpty)
    sb.writeln('sample misses (B rename): ${missB.join(', ')}');
  // false hits: how many sampled variants matched a *different* member too
  return sb.toString();
}

/// Scaling probe: [shape] 'chain' (every nested level uses all earlier vars -> n ~ d^2),
/// 'wide' (one call with k distinct free vars), 'deep' (deep nesting, 3 vars).
String runScaling() {
  final sb = StringBuffer(
    'scaling probe (time per probe, ns/token, union steps per node)\n',
  );
  String gen(String shape, int k) {
    final b = StringBuffer();
    if (shape == 'chain') {
      b.write('void f(int p0) {\n');
      for (var i = 1; i <= k; i++) {
        final uses =
            [for (var j = 0; j < i; j++) j == 0 ? 'p0' : 'v$j'].join(' + ');
        b.write('{ var v$i = $uses;\n');
      }
      b.write('use(v$k);\n');
      for (var i = 0; i < k; i++) {
        b.write('}\n');
      }
      b.write('}\n');
    } else if (shape == 'wide') {
      b.write(
        'void f(${[for (var i = 0; i < k; i++) 'int a$i'].join(', ')}) {\n',
      );
      b.write('  g(${[for (var i = 0; i < k; i++) 'a$i'].join(', ')});\n');
      b.write(
        '  h(g(${[for (var i = 0; i < k; i++) 'a$i'].join(', ')}), 1);\n}\n',
      );
    } else {
      b.write('void f(int a, int b, int c) {\n');
      for (var i = 0; i < k; i++) {
        b.write('if (a > $i) { var t$i = b + c;\n');
      }
      b.write('use(a);\n');
      for (var i = 0; i < k; i++) {
        b.write('}\n');
      }
      b.write('}\n');
    }
    return b.toString();
  }

  for (final shape in <String>['deep', 'chain', 'wide']) {
    final sizes = shape == 'wide'
        ? <int>[250, 500, 1000, 2000, 4000]
        : <int>[50, 100, 200, 400, 800];
    for (final k in sizes) {
      final src = gen(shape, k);
      final c = UlfCorpus();
      final sw = Stopwatch()..start();
      try {
        c.addFile('s.dart', src);
      } on Object catch (e) {
        sb.writeln('$shape k=$k: FAILED $e');
        continue;
      }
      final us = c.hashWatch.elapsedMicroseconds;
      sb.writeln(
        '${shape.padRight(6)} k=${k.toString().padLeft(5)} bytes=${src.length.toString().padLeft(8)} '
        'nodes=${c.table.length.toString().padLeft(6)} maxDepth=${c.hasher.maxDepthSeen.toString().padLeft(5)} '
        'hash=${(us / 1000).toStringAsFixed(1).padLeft(8)}ms unionSteps=${c.hasher.fvMergeSteps.toString().padLeft(10)} '
        'total=${sw.elapsedMilliseconds}ms',
      );
    }
  }
  return sb.toString();
}
