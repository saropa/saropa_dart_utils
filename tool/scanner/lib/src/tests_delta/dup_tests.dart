/// Duplicate-test detection (profile `tests`): clusters of copy-pasted test bodies
/// that differ only in literal data, proposed as table-driven tests. Review-only,
/// severity info, never `safe`.
///
/// Uses the clone detector's public API (`extractFile` + `CloneDetector`) over one
/// synthetic function per test body; literal values are abstracted by its struct
/// hash, then clusters are split by group and by called-symbol/matcher signature.
library;

import 'dart:io';

import 'package:analyzer/dart/analysis/features.dart';
import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:path/path.dart' as p;

import '../clones/clones.dart';
import '../models.dart';
import 'literals.dart';

const int dupMinMembers = 4;
const double dupSimilarity = 0.95;
const int dupMaxSlots = 3;
const String dupRuleId = 'tests.table-driven';

class _Slot {
  _Slot(this.offset, this.end, this.kind, this.value);
  final int offset, end;
  final String kind; // String | int | double | bool | Null
  final String value; // source text
}

class _DupTest {
  _DupTest({
    required this.file,
    required this.source,
    required this.groupKey,
    required this.title,
    required this.stmt,
    required this.fn,
    required this.slots,
    required this.signature,
    required this.lineStart,
  });
  final String file;
  final String source;
  final String groupKey;
  final String title;
  final ExpressionStatement stmt;
  final FunctionExpression fn;
  final List<_Slot> slots;
  final String signature;
  final List<int> lineStart;
}

class _Collector extends RecursiveAstVisitor<void> {
  _Collector(this.file, this.source, this.out);
  final String file;
  final String source;
  final List<_DupTest> out;
  final List<String> groups = <String>[];

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final n = node.methodName.name;
    final args = node.argumentList.arguments;
    if (node.target == null && n == 'group' && args.isNotEmpty) {
      groups.add(
        args.first is SimpleStringLiteral
            ? (args.first as SimpleStringLiteral).value
            : args.first.toSource(),
      );
      super.visitMethodInvocation(node);
      groups.removeLast();
      return;
    }
    if (node.target == null &&
        n == 'test' &&
        args.length == 2 &&
        args.first is SimpleStringLiteral &&
        args[1] is FunctionExpression &&
        node.parent is ExpressionStatement) {
      final fn = args[1] as FunctionExpression;
      final b = _Body();
      fn.body.accept(b);
      if (b.eligible && !fn.body.isAsynchronous) {
        final ls = <int>[0];
        for (var i = 0; i < source.length; i++) {
          if (source.codeUnitAt(i) == 10) ls.add(i + 1);
        }
        out.add(
          _DupTest(
            file: file,
            source: source,
            groupKey: '$file|${groups.join('>')}',
            title: (args.first as SimpleStringLiteral).value,
            stmt: node.parent! as ExpressionStatement,
            fn: fn,
            slots: b.slots,
            signature: '${b.statements}|${b.names.join(',')}',
            lineStart: ls,
          ),
        );
      }
      return;
    }
    super.visitMethodInvocation(node);
  }
}

const Set<String> _unsuitable = <String>{
  'when',
  'verify',
  'verifyNever',
  'verifyInOrder',
  'mock',
  'matchesGoldenFile',
  'pumpWidget',
  'tester',
};

class _Body extends RecursiveAstVisitor<void> {
  final List<_Slot> slots = <_Slot>[];
  final List<String> names = <String>[];
  final Set<String> locals = <String>{};
  final List<String> _rawNames = <String>[];
  bool bad = false;
  bool hasExpect = false;
  int statements = 0;

  bool get eligible {
    names
      ..clear()
      ..addAll(_rawNames.where((n) => !locals.contains(n)));
    return !bad && hasExpect;
  }

  @override
  void visitBlock(Block node) {
    statements += node.statements.length;
    super.visitBlock(node);
  }

  @override
  void visitExpressionFunctionBody(ExpressionFunctionBody node) {
    statements++;
    super.visitExpressionFunctionBody(node);
  }

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    locals.add(node.name.lexeme);
    super.visitVariableDeclaration(node);
  }

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    if (_unsuitable.contains(node.name)) bad = true;
    _rawNames.add(node.name);
    super.visitSimpleIdentifier(node);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (node.target == null && node.methodName.name == 'expect')
      hasExpect = true;
    super.visitMethodInvocation(node);
  }

  @override
  void visitSimpleStringLiteral(SimpleStringLiteral node) {
    slots.add(_Slot(node.offset, node.end, 'String', node.toSource()));
  }

  @override
  void visitStringInterpolation(StringInterpolation node) {
    bad = true;
  }

  @override
  void visitIntegerLiteral(IntegerLiteral node) {
    slots.add(_Slot(node.offset, node.end, 'int', node.toSource()));
  }

  @override
  void visitDoubleLiteral(DoubleLiteral node) {
    slots.add(_Slot(node.offset, node.end, 'double', node.toSource()));
  }

  @override
  void visitBooleanLiteral(BooleanLiteral node) {
    slots.add(_Slot(node.offset, node.end, 'bool', node.toSource()));
  }

  @override
  void visitNullLiteral(NullLiteral node) {
    slots.add(_Slot(node.offset, node.end, 'Null', 'null'));
  }

  @override
  void visitIfStatement(IfStatement node) {
    bad = true;
  }

  @override
  void visitForStatement(ForStatement node) {
    bad = true;
  }

  @override
  void visitWhileStatement(WhileStatement node) {
    bad = true;
  }

  @override
  void visitSwitchStatement(SwitchStatement node) {
    bad = true;
  }

  @override
  void visitConditionalExpression(ConditionalExpression node) {
    bad = true;
  }

  @override
  void visitAwaitExpression(AwaitExpression node) {
    bad = true;
  }
}

String _typeOf(Iterable<String> kinds) {
  final ks = kinds.toSet();
  final nullable = ks.remove('Null');
  String t;
  if (ks.isEmpty) {
    t = 'Object?';
    return t;
  }
  if (ks.length == 1) {
    t = ks.first;
  } else if (ks.difference(<String>{'int', 'double'}).isEmpty) {
    t = 'num';
  } else {
    return 'Object?';
  }
  return nullable ? '$t?' : t;
}

(int, int) _lc(List<int> ls, int offset) {
  var lo = 0, hi = ls.length - 1;
  while (lo < hi) {
    final mid = (lo + hi + 1) >> 1;
    if (ls[mid] <= offset) {
      lo = mid;
    } else {
      hi = mid - 1;
    }
  }
  return (lo + 1, offset - ls[lo] + 1);
}

/// Whole-line range of [s] (includes the trailing newline when only whitespace follows).
Range _lineRange(_DupTest t, AstNode s, {required bool wholeLine}) {
  var start = s.offset;
  var end = s.end;
  if (wholeLine) {
    var a = start;
    while (a > 0 && (t.source[a - 1] == ' ' || t.source[a - 1] == '\t')) {
      a--;
    }
    if (a == 0 || t.source[a - 1] == '\n') start = a;
    var e = end;
    while (e < t.source.length &&
        (t.source[e] == ' ' || t.source[e] == '\t' || t.source[e] == '\r')) {
      e++;
    }
    if (e < t.source.length && t.source[e] == '\n') end = e + 1;
  }
  final a = _lc(t.lineStart, start);
  final b = _lc(t.lineStart, end);
  return Range(startLine: a.$1, startCol: a.$2, endLine: b.$1, endCol: b.$2);
}

String _str(String v) => quoteDart(v);

/// Builds the table-driven replacement text for [members] (first test is the template).
String _tableText(List<_DupTest> members, List<int> varying, int indent) {
  final first = members.first;
  final types = <String>[
    for (final s in varying) _typeOf(members.map((m) => m.slots[s].kind)),
  ];
  final vars = <String>[for (var i = 0; i < varying.length; i++) 'v${i + 1}'];
  final fnStart = first.fn.offset;
  var body = first.source.substring(fnStart, first.fn.end);
  for (final i in varying.reversed) {
    final s = first.slots[i];
    body = body.replaceRange(
      s.offset - fnStart,
      s.end - fnStart,
      vars[varying.indexOf(i)],
    );
  }
  final pad = ' ' * indent;
  final titles = <String>[];
  for (final m in members) {
    var t = m.title;
    var n = 2;
    while (titles.contains(t)) {
      t = '${m.title} ($n)';
      n++;
    }
    titles.add(t);
  }
  final rows = StringBuffer();
  for (var r = 0; r < members.length; r++) {
    final vals = <String>[
      _str(titles[r]),
      for (final s in varying) members[r].slots[s].value,
    ];
    rows.writeln('$pad    (${vals.join(', ')}),');
  }
  final tuple = <String>['String', ...types].join(', ');
  final names = <String>['name', ...vars].join(', ');
  return '${pad}for (final ($names) in <($tuple)>[\n$rows$pad]) {\n$pad  test(name, ${body.replaceAll('\n', '\n  ')});\n$pad}';
}

/// Detects duplicate-test clusters under [root] (`test/**`, `integration_test/**` excluded: never altered).
Future<List<Finding>> findDuplicateTests(String root, {int jobs = 1}) async {
  final tests = <_DupTest>[];
  final dir = Directory(p.join(root, 'test'));
  if (!dir.existsSync()) return <Finding>[];
  final files =
      dir
          .listSync(recursive: true, followLinks: false)
          .whereType<File>()
          .where((f) => f.path.endsWith('_test.dart'))
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));
  for (final f in files) {
    final rel = p.posix.joinAll(p.split(p.relative(f.path, from: root)));
    if (rel.contains('/.dart_tool/')) continue;
    final src = f.readAsStringSync();
    final ParseStringResult res;
    try {
      res = parseString(
        content: src,
        throwIfDiagnostics: false,
        featureSet: FeatureSet.latestLanguageVersion(),
      );
    } on Object {
      continue;
    }
    // Flutter widget/golden files are never offered.
    if (src.contains('matchesGoldenFile') || src.contains('testWidgets(')) {
      final c = _Collector(rel, src, tests);
      res.unit.accept(c);
      tests.removeWhere((t) => t.file == rel);
      continue;
    }
    res.unit.accept(_Collector(rel, src, tests));
  }
  if (tests.length < dupMinMembers) return <Finding>[];

  // One synthetic function per test body, fed to the clone detector.
  final units = <String, FileUnit>{};
  for (var i = 0; i < tests.length; i++) {
    final t = tests[i];
    final body = t.fn.body;
    String inner;
    if (body is ExpressionFunctionBody) {
      inner = '${body.expression.toSource()};';
    } else {
      inner = t.source.substring(body.offset + 1, body.end - 1);
    }
    final u = extractFile(
      't$i',
      'void tt$i() {\n$inner\n}\n',
      minStatements: 1,
    );
    if (u != null) units['t$i'] = u;
  }
  final clusters = CloneDetector(
    minOccurrences: dupMinMembers,
    similarity: dupSimilarity,
  ).detect(units);

  final out = <Finding>[];
  for (final c in clusters) {
    final ids = <int>{
      for (final b in c.blocks)
        // tryParse: a block id that is not numeric is skipped (not counted as
        // a member) instead of throwing and aborting the duplicate-test scan.
        if (b.kind == BlockKind.function)
          if (int.tryParse(b.file.substring(1)) case final int id) id,
    };
    if (ids.length < dupMinMembers) continue;
    // Split by group + signature.
    final buckets = <String, List<_DupTest>>{};
    for (final i in ids.toList()..sort()) {
      final t = tests[i];
      buckets
          .putIfAbsent('${t.groupKey}|${t.signature}', () => <_DupTest>[])
          .add(t);
    }
    for (final members in buckets.values) {
      if (members.length < dupMinMembers) continue;
      final f = _proposal(members, c.similarity);
      if (f == null) continue;
      out.add(f);
    }
  }
  out.sort(
    (a, b) => a.file != b.file
        ? a.file.compareTo(b.file)
        : a.range.startLine.compareTo(b.range.startLine),
  );
  return out;
}

Finding? _proposal(List<_DupTest> members, double similarity) {
  final n = members.first.slots.length;
  if (members.any((m) => m.slots.length != n)) return null;
  final varying = <int>[
    for (var i = 0; i < n; i++)
      if (members.map((m) => m.slots[i].value).toSet().length > 1) i,
  ];
  if (varying.isEmpty || varying.length > dupMaxSlots) return null;
  // A table row is only sound when every row has the same kinds per slot (or null).
  for (final s in varying) {
    final kinds = members.map((m) => m.slots[s].kind).toSet()..remove('Null');
    if (kinds.length > 1 &&
        kinds.difference(<String>{'int', 'double'}).isNotEmpty)
      return null;
  }
  final first = members.first;
  final firstLc = _lc(first.lineStart, first.stmt.offset);
  final indent = firstLc.$2 - 1;
  final text = _tableText(members, varying, indent);
  final edits = <Edit>[
    Edit(
      file: first.file,
      range: _lineRange(first, first.stmt, wholeLine: true),
      newText: '$text\n',
    ),
    for (final m in members.skip(1))
      Edit(
        file: m.file,
        range: _lineRange(m, m.stmt, wholeLine: true),
        newText: '',
      ),
  ];
  final r0 = _lineRange(first, first.stmt, wholeLine: false);
  final group = first.groupKey.split('|').last;
  final msg =
      '${members.length} tests${group.isEmpty ? '' : ' in group "$group"'} differ only in ${varying.length} data value(s): '
      'propose one table-driven test (${members.length} tests -> 1 loop of ${members.length} rows; test count unchanged, each row keeps its own title). Review before applying.';
  return Finding(
    kind: 'near-duplicate',
    ruleId: dupRuleId,
    file: first.file,
    range: r0,
    severity: 'info',
    message: msg,
    snippet: first.source
        .substring(first.stmt.offset, first.stmt.end)
        .split('\n')
        .first
        .trim(),
    hash: h8(
      '$dupRuleId|${first.file}|${first.groupKey}|${members.map((m) => m.title).join('|')}',
    ),
    fix: Fix(safety: 'review', edits: edits),
    related: <Related>[
      for (final m in members.skip(1))
        Related(file: m.file, range: _lineRange(m, m.stmt, wholeLine: false)),
    ],
    confidence: similarity < dupSimilarity ? similarity : dupSimilarity,
  );
}
