/// Maps project tests to the helper a finding wants to replace and classifies
/// them against the util test index. Report only: nothing here edits or deletes files.
library;

import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/analysis/features.dart';
import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:path/path.dart' as p;

import '../catalog/catalog.dart' show CatalogEntry;
import '../json_access.dart'; // jsonReq/jsonOpt: lint-clean JSON reads
import '../models.dart';
// Sorted: '../round_to' sorts after '../models', before sibling imports.
import '../round_to.dart'; // roundTo: tryParse-based rounding (replaces double.parse)
import 'literals.dart';
import 'test_parser.dart';
import 'util_index.dart';

const int deltaSchema = 1;
const double directThreshold = 0.6;
const double indirectThreshold = 0.3;

/// Parses a Findings JSON document (`{findings:[..]}`, a bare list, or JSONL).
List<Finding> readFindings(String text) {
  final t = text.trim();
  if (t.isEmpty) return <Finding>[];
  Object? decoded;
  try {
    decoded = jsonDecode(t);
  } on FormatException {
    decoded = <dynamic>[
      for (final l in const LineSplitter().convert(t))
        if (l.trim().isNotEmpty) jsonDecode(l),
    ];
  }
  final list = decoded is Map
      ? (jsonOpt<List<dynamic>>(decoded, 'findings') ?? <dynamic>[])
      : decoded as List<dynamic>;
  return <Finding>[
    for (final e in list) Finding.fromJson(e as Map<String, dynamic>),
  ];
}

String findingHash(Finding f) => f.hash.isNotEmpty ? f.hash : h8(f.fingerprint);

/// The helper a finding is about and the util member that replaces it.
class FindingTarget {
  FindingTarget({
    required this.finding,
    required this.localName,
    required this.localFile,
    required this.utilMember,
    required this.utilImport,
    required this.template,
    this.getter = false,
  });
  final Finding finding;
  final String? localName;
  final String? localFile;
  final String utilMember;
  final String utilImport;
  final String? template;

  /// True when the util member is a getter (`recv.member`, no call parentheses).
  final bool getter;

  String get utilId =>
      utilImport.isEmpty ? finding.ruleId : '$utilImport#$utilMember';
  String get localSymbol =>
      localName == null ? '' : '${localFile ?? finding.file}#$localName';
}

class _Fn {
  _Fn(this.name, this.file, this.start, this.end, this.thin, this.callees);
  final String name;
  final String file;
  final int start, end;
  final bool thin;
  final Set<String> callees;
}

class _FnCollector extends RecursiveAstVisitor<void> {
  _FnCollector(this.file, this.out);
  final String file;
  final List<_Fn> out;

  void _add(String name, AstNode node, FunctionBody body) {
    final c = _CallScan();
    body.accept(c);
    out.add(
      _Fn(
        name,
        file,
        node.offset,
        node.end,
        !c.branching && c.calls == 1,
        c.names,
      ),
    );
  }

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {
    _add(node.name.lexeme, node, node.functionExpression.body);
    super.visitFunctionDeclaration(node);
  }

  @override
  void visitMethodDeclaration(MethodDeclaration node) {
    _add(node.name.lexeme, node, node.body);
    super.visitMethodDeclaration(node);
  }
}

class _CallScan extends RecursiveAstVisitor<void> {
  final Set<String> names = <String>{};
  int calls = 0;
  bool branching = false;
  @override
  void visitMethodInvocation(MethodInvocation node) {
    calls++;
    names.add(node.methodName.name);
    super.visitMethodInvocation(node);
  }

  @override
  void visitFunctionExpressionInvocation(FunctionExpressionInvocation node) {
    calls++;
    super.visitFunctionExpressionInvocation(node);
  }

  @override
  void visitPropertyAccess(PropertyAccess node) {
    names.add(node.propertyName.name);
    super.visitPropertyAccess(node);
  }

  @override
  void visitPrefixedIdentifier(PrefixedIdentifier node) {
    names.add(node.identifier.name);
    super.visitPrefixedIdentifier(node);
  }

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    names.add(node.name);
    super.visitSimpleIdentifier(node);
  }

  @override
  void visitIfStatement(IfStatement node) {
    branching = true;
    super.visitIfStatement(node);
  }

  @override
  void visitForStatement(ForStatement node) {
    branching = true;
    super.visitForStatement(node);
  }

  @override
  void visitWhileStatement(WhileStatement node) {
    branching = true;
    super.visitWhileStatement(node);
  }

  @override
  void visitSwitchStatement(SwitchStatement node) {
    branching = true;
    super.visitSwitchStatement(node);
  }

  @override
  void visitConditionalExpression(ConditionalExpression node) {
    branching = true;
    super.visitConditionalExpression(node);
  }

  @override
  void visitBinaryExpression(BinaryExpression node) {
    final op = node.operator.lexeme;
    if (op == '&&' || op == '||' || op == '??') branching = true;
    super.visitBinaryExpression(node);
  }
}

List<int> _lineStarts(String s) {
  final r = <int>[0];
  for (var i = 0; i < s.length; i++) {
    if (s.codeUnitAt(i) == 10) r.add(i + 1);
  }
  return r;
}

int _offsetOf(List<int> ls, int line, int col) {
  final l = (line - 1).clamp(0, ls.length - 1);
  return ls[l] + col - 1;
}

List<String> _words(String id) {
  final spaced = id
      .replaceAllMapped(RegExp(r'([a-z0-9])([A-Z])'), (m) => '${m[1]} ${m[2]}')
      .replaceAll('_', ' ');
  return spaced
      .toLowerCase()
      .split(RegExp(r'\s+'))
      .where((w) => w.isNotEmpty)
      .toList();
}

bool _titleMentions(String title, String symbol) {
  final ws = _words(symbol);
  if (ws.isEmpty) return false;
  final flat = title.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
  if (flat.contains(ws.join(''))) return true;
  final tw = title.toLowerCase().split(RegExp(r'[^a-z0-9]+')).toSet();
  return ws.length > 1 && ws.every(tw.contains);
}

/// Everything needed to analyse one project.
class ProjectIndex {
  ProjectIndex(this.root) {
    final pub = File(p.join(root, 'pubspec.yaml'));
    if (pub.existsSync()) {
      packageName = RegExp(
            r'^name:\s*(\S+)',
            multiLine: true,
          ).firstMatch(pub.readAsStringSync())?.group(1) ??
          '';
    }
    final lock = File(p.join(root, 'pubspec.lock'));
    if (lock.existsSync()) {
      final m = RegExp(
        r'^  saropa_dart_utils:\s*\n(?:    .*\n)*?    version: "([^"]+)"',
        multiLine: true,
      ).firstMatch(lock.readAsStringSync());
      pinnedUtilVersion = m?.group(1) ?? '';
    }
  }
  final String root;
  String packageName = '';
  String pinnedUtilVersion = '';
  final List<_Fn> _fns = <_Fn>[];
  final Map<String, List<int>> _lineStartsByFile = <String, List<int>>{};
  bool _libLoaded = false;
  List<ParsedTestFile>? _tests;

  String rel(String abs) =>
      p.posix.joinAll(p.split(p.relative(abs, from: root)));

  Iterable<File> _dart(String sub) sync* {
    final d = Directory(p.join(root, sub));
    if (!d.existsSync()) return;
    final all = d
        .listSync(recursive: true, followLinks: false)
        .whereType<File>()
        .where((f) => f.path.endsWith('.dart'))
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    for (final f in all) {
      final r = rel(f.path);
      if (r.contains('/.dart_tool/') ||
          r.endsWith('.g.dart') ||
          r.endsWith('.freezed.dart') ||
          r.endsWith('.mocks.dart')) continue;
      yield f;
    }
  }

  void _loadLib() {
    if (_libLoaded) return;
    _libLoaded = true;
    for (final f in _dart('lib')) {
      final r = rel(f.path);
      try {
        final src = f.readAsStringSync();
        _lineStartsByFile[r] = _lineStarts(src);
        parseString(
          content: src,
          throwIfDiagnostics: false,
          featureSet: FeatureSet.latestLanguageVersion(),
        ).unit.accept(_FnCollector(r, _fns));
      } on Object {
        continue;
      }
    }
  }

  /// Parsed `test/**` and `integration_test/**` files (generated mocks excluded).
  List<ParsedTestFile> tests() => _tests ??= <ParsedTestFile>[
        for (final sub in const <String>['test', 'integration_test'])
          for (final f in _dart(sub))
            if (f.path.endsWith('_test.dart'))
              if (parseTestFile(rel(f.path), f.readAsStringSync())
                  case final pf?)
                pf,
      ];

  /// Enclosing function of a finding.
  (String?, String?) enclosing(Finding f) {
    _loadLib();
    final ls = _lineStartsByFile[f.file];
    if (ls == null) return (null, null);
    final off = _offsetOf(ls, f.range.startLine, f.range.startCol);
    _Fn? best;
    for (final fn in _fns) {
      if (fn.file != f.file || off < fn.start || off >= fn.end) continue;
      if (best == null || fn.end - fn.start < best.end - best.start) best = fn;
    }
    return (best?.name, best?.file);
  }

  /// Thin wrappers (1 call, no branching) that call [symbol].
  Set<String> thinCallers(String symbol) {
    _loadLib();
    return <String>{
      for (final fn in _fns)
        if (fn.thin && fn.name != symbol && fn.callees.contains(symbol))
          fn.name,
    };
  }
}

FindingTarget targetFor(
  ProjectIndex px,
  Finding f,
  Map<String, CatalogEntry> byId,
) {
  final e = byId[f.ruleId];
  var member = '';
  if (e != null && e.util.isNotEmpty) member = e.util.split('.').last;
  if (member.isEmpty && f.fix != null) {
    final nt = f.fix!.edits.isEmpty ? '' : f.fix!.edits.first.newText;
    final m = RegExp(r'([A-Za-z_]\w*)\s*(?:\(|$)').allMatches(nt).toList();
    if (m.isNotEmpty) member = m.last.group(1)!;
  }
  if (member.isEmpty) member = f.ruleId.split('.').last;
  var imp = e?.import ?? '';
  if (imp.isEmpty && f.fix != null && f.fix!.addImports.isNotEmpty)
    imp = f.fix!.addImports.first;
  final (name, file) =
      f.file.startsWith('test/') ? (null, null) : px.enclosing(f);
  return FindingTarget(
    finding: f,
    localName: name,
    localFile: file,
    utilMember: member,
    utilImport: imp,
    template: e?.replacement,
    getter: e != null &&
        RegExp('\\bget\\s+${RegExp.escape(member)}\\b').hasMatch(e.notes),
  );
}

class Mapping {
  Mapping(this.score, this.kind, this.signals);
  final double score;
  final String kind;
  final List<String> signals;
  Map<String, dynamic> toJson() => <String, dynamic>{
        'score': roundTo(score, 2),
        'kind': kind,
        'signals': signals,
      };
}

Mapping? mapTest(
  ProjectIndex px,
  ParsedTestFile file,
  ParsedTest t,
  FindingTarget tg,
) {
  final s = tg.localName;
  if (s == null) return null;
  var score = 0.0;
  final signals = <String>[];
  final importsDefining = _importsDefining(px, file, tg.localFile);
  // A same-named helper declared in the test file itself is a name collision, not a call.
  final calls =
      t.names.contains(s) && (!file.declared.contains(s) || importsDefining);
  if (calls) {
    score += 0.5;
    signals.add('call');
  }
  if (importsDefining) {
    score += 0.2;
    signals.add('import');
  }
  if (_titleMentions('${t.groups.join(' ')} ${t.title}', s)) {
    score += 0.2;
    signals.add('title');
  }
  if (!calls) {
    final wrappers = px.thinCallers(s);
    if (wrappers.any(t.names.contains)) {
      score += 0.1;
      signals.add('transitive');
    }
  }
  final kind = score >= directThreshold
      ? 'direct'
      : (score >= indirectThreshold ? 'indirect' : 'unmapped');
  if (kind == 'unmapped') return null;
  return Mapping(score, kind, signals);
}

bool _importsDefining(ProjectIndex px, ParsedTestFile file, String? defining) {
  if (defining == null) return false;
  final mirror = file.path.startsWith('test/') &&
          file.path.endsWith('_test.dart')
      ? 'lib/${file.path.substring(5, file.path.length - '_test.dart'.length)}.dart'
      : '';
  if (mirror == defining) return true;
  for (final u in file.imports) {
    if (px.packageName.isNotEmpty &&
        u ==
            'package:${px.packageName}/${defining.startsWith('lib/') ? defining.substring(4) : defining}') {
      return true;
    }
    if (!u.contains(':')) {
      final r = p.posix.normalize(p.posix.join(p.posix.dirname(file.path), u));
      if (r == defining) return true;
    }
  }
  return false;
}

/// Result of classifying one mapped test.
class TestDelta {
  TestDelta(
    this.file,
    this.test,
    this.mapping,
    this.cls,
    this.cases,
    this.reason,
    this.indirect,
  );
  final ParsedTestFile file;
  final ParsedTest test;
  final Mapping mapping;
  final String cls;
  final List<Map<String, dynamic>> cases;
  final String? reason;
  final bool indirect;

  bool get hasNovelCase => cases.any((c) => c['status'] == 'novel');

  Map<String, dynamic> toJson() {
    final op = switch (cls) {
      'redundant' => indirect ? 'keep' : 'delete',
      'upstream-candidate' => 'upstream',
      'retarget' => 'retarget',
      _ => 'keep',
    };
    final safety = switch (cls) {
      'behaviour-diff' => 'unsafe',
      'opaque' => 'review',
      _ => 'review',
    };
    return <String, dynamic>{
      'file': file.path,
      'range': Range(
        startLine: test.startLine,
        startCol: test.startCol,
        endLine: test.endLine,
        endCol: test.endCol,
      ).toJson(),
      'title': test.title,
      'group': test.groups.join(' > '),
      'mapping': mapping.toJson(),
      'class': cls,
      if (reason != null) 'reason': reason,
      'cases': cases,
      'action': <String, dynamic>{
        'op': op,
        'edits': <dynamic>[],
        'safety': safety,
        'note': 'report only: this tool never deletes or rewrites tests',
      },
    };
  }
}

const Set<String> _opaqueFlags = <String>{'mock', 'verify', 'golden', 'widget'};

TestDelta classifyTest(
  ProjectIndex px,
  ParsedTestFile file,
  ParsedTest t,
  Mapping m,
  FindingTarget tg,
  UtilTestsIndex index, {
  required bool indexStale,
}) {
  final s = tg.localName!;
  final cases = <Map<String, dynamic>>[];
  var anyDiff = false,
      anyUnknown = false,
      anyNovel = false,
      anyOpaque = false,
      allCovered = true;
  var literalCases = 0;
  for (final c in t.cases) {
    final isLocal = c.member == s;
    if (!isLocal && !c.callsNames.contains(s)) continue;
    if (!isLocal || !c.isLiteral) {
      cases.add(<String, dynamic>{
        'in': null,
        'out': null,
        'status': 'opaque',
        'utilCovers': false,
        'line': c.line,
      });
      anyOpaque = true;
      allCovered = false;
      continue;
    }
    literalCases++;
    final r = indexStale
        ? (status: 'unknown', match: null)
        : index.lookup(tg.utilMember, c.inputs!, c.out!);
    final covered = r.status == 'covered';
    if (r.status == 'diff') anyDiff = true;
    if (r.status == 'unknown') anyUnknown = true;
    if (r.status == 'novel') anyNovel = true;
    if (!covered) allCovered = false;
    cases.add(<String, dynamic>{
      'in': c.inputs,
      'out': c.out,
      'status': r.status,
      'utilCovers': covered,
      'utilTest': r.match?.location,
      if (r.status == 'diff') 'utilTitle': r.match?.title,
      if (r.status == 'novel')
        'classes': (inputClasses(c.inputs!, c.out!)
            .difference(index.members[tg.utilMember]?.classes ?? <String>{})
            .toList()
          ..sort()),
      'line': c.line,
    });
  }
  if (cases.isEmpty) {
    cases.add(<String, dynamic>{
      'in': null,
      'out': null,
      'status': 'opaque',
      'utilCovers': false,
    });
    anyOpaque = true;
    allCovered = false;
  }
  final indirect = m.kind != 'direct';
  String cls;
  String? reason;
  final flagged = t.flags.intersection(_opaqueFlags);
  if (file.path.startsWith('integration_test/')) {
    cls = 'opaque';
    reason = 'integration-test (never altered; not run, device needed)';
  } else if (flagged.isNotEmpty) {
    cls = 'opaque';
    reason = flagged.contains('golden')
        ? 'golden-risk: golden tests are never edited or deleted'
        : flagged.contains('widget')
            ? 'widget-test: mapped as indirect only; re-run needed'
            : 'mocks/stubs: changing the helper breaks the stub';
  } else if (anyDiff) {
    cls = 'behaviour-diff';
  } else if (anyUnknown) {
    cls = 'opaque';
    reason = indexStale
        ? 'util-index-version-mismatch: index ${index.utilVersion} vs pinned ${px.pinnedUtilVersion}'
        : 'util-index-lacks-member: ${tg.utilMember}';
  } else if (literalCases == 0) {
    cls = 'opaque';
    reason = 'non-literal inputs or expectations';
  } else if (allCovered && !anyOpaque) {
    cls = 'redundant';
  } else if (anyNovel) {
    cls = 'upstream-candidate';
  } else {
    cls = 'retarget';
  }
  return TestDelta(file, t, m, cls, cases, reason, indirect);
}

/// One record of tests_delta.json.
class DeltaRecord {
  DeltaRecord(this.target, this.deltas);
  final FindingTarget target;
  final List<TestDelta> deltas;

  int count(String cls) => deltas.where((d) => d.cls == cls).length;
  bool get hasBehaviourDiff => count('behaviour-diff') > 0;

  Map<String, dynamic> toJson() {
    final f = target.finding;
    final before = f.fix?.safety ?? 'review';
    final after =
        hasBehaviourDiff ? (before == 'safe' ? 'review' : 'unsafe') : before;
    return <String, dynamic>{
      'schema': deltaSchema,
      'findingHash': findingHash(f),
      'ruleId': f.ruleId,
      'localSymbol': target.localSymbol,
      'util': target.utilId,
      'tests': <dynamic>[for (final d in deltas) d.toJson()],
      'summary': <String, dynamic>{
        'redundant': count('redundant'),
        'upstream': count('upstream-candidate'),
        'retarget': count('retarget'),
        'behaviourDiff': count('behaviour-diff'),
        'opaque': count('opaque'),
      },
      'finding': <String, dynamic>{
        'safetyBefore': before,
        'safetyAfter': after,
        'blocked': hasBehaviourDiff,
        'riskRaised': hasBehaviourDiff,
      },
      'coverageDelta': <String, dynamic>{
        'before': null,
        'after': null,
        'note': 'lcov optional (not collected)',
      },
    };
  }
}

class TestsDeltaResult {
  TestsDeltaResult(
    this.records, {
    required this.testsFound,
    required this.indexStale,
    required this.indexMembers,
  });
  final List<DeltaRecord> records;
  final int testsFound;
  final bool indexStale;
  final int indexMembers;

  int total(String cls) => records.fold<int>(0, (a, r) => a + r.count(cls));

  Map<String, dynamic> toJson({
    List<Map<String, dynamic>> duplicates = const <Map<String, dynamic>>[],
  }) =>
      <String, dynamic>{
        'schema': deltaSchema,
        'tool': 'saropa_scan tests',
        'testsFound': testsFound,
        'utilIndex': <String, dynamic>{
          'members': indexMembers,
          'stale': indexStale,
        },
        'records': <dynamic>[for (final r in records) r.toJson()],
        'summary': <String, dynamic>{
          'redundant': total('redundant'),
          'upstream': total('upstream-candidate'),
          'retarget': total('retarget'),
          'behaviourDiff': total('behaviour-diff'),
          'opaque': total('opaque'),
        },
        if (duplicates.isNotEmpty) 'duplicates': duplicates,
      };

  /// Human-readable summary.
  String summary() {
    final b = StringBuffer();
    final s = <String>[
      'redundant ${total('redundant')}',
      'upstream-candidate ${total('upstream-candidate')}',
      'retarget ${total('retarget')}',
      'behaviour-diff ${total('behaviour-diff')}',
      'opaque ${total('opaque')}',
    ];
    b.writeln(
      'Test delta: ${records.length} finding(s), $testsFound project test(s) scanned; ${s.join(', ')}.',
    );
    if (indexStale)
      b.writeln(
        'Note: util test index version differs from the pinned saropa_dart_utils; nothing is classified redundant.',
      );
    if (indexMembers == 0)
      b.writeln(
        'Note: util tests index not found (assets/catalog/$utilTestsIndexFile); run `dart run tool/gen_util_tests_index.dart`.',
      );
    for (final r in records) {
      if (r.deltas.isEmpty) continue;
      final f = r.target.finding;
      b.writeln('');
      b.writeln(
        '${r.target.localSymbol.isEmpty ? f.file : r.target.localSymbol}  ->  ${r.target.utilId}',
      );
      for (final d in r.deltas) {
        final tag = switch (d.cls) {
          'behaviour-diff' => 'BEHAVIOUR-DIFF',
          'upstream-candidate' => 'upstream',
          _ => d.cls,
        };
        b.writeln(
          '  [${tag.padRight(14)}] ${d.file.path}:${d.test.startLine} "${d.test.title}" (${d.mapping.kind} ${d.mapping.score.toStringAsFixed(1)})'
          '${d.reason == null ? '' : ' - ${d.reason}'}',
        );
        for (final c in d.cases.where((c) => c['status'] == 'diff')) {
          b.writeln(
            '      project expects ${c['out']} for ${c['in']}, util test ${c['utilTest']} ("${c['utilTitle']}") expects otherwise',
          );
        }
      }
      if (r.hasBehaviourDiff) {
        b.writeln(
          '  ! migration hazard: the replacement is not equivalent; fix blocked, risk raised.',
        );
      }
      final lose =
          r.deltas.where((d) => d.cls == 'redundant' && !d.indirect).toList();
      if (lose.isNotEmpty) {
        b.writeln(
          '  Redundant tests (covered by util tests; nothing is deleted by this tool):',
        );
        for (final d in lose) {
          b.writeln(
            '    - ${d.file.path}:${d.test.startLine} "${d.test.title}"',
          );
        }
      }
    }
    return b.toString();
  }
}

/// Core entry: maps and classifies tests for every finding.
TestsDeltaResult analyzeTests({
  required String root,
  required List<Finding> findings,
  required List<CatalogEntry> catalog,
  required UtilTestsIndex index,
}) {
  final px = ProjectIndex(root);
  final byId = <String, CatalogEntry>{for (final e in catalog) e.id: e};
  final stale = index.utilVersion.isNotEmpty &&
      px.pinnedUtilVersion.isNotEmpty &&
      index.utilVersion != px.pinnedUtilVersion;
  final tests = px.tests();
  final records = <DeltaRecord>[];
  for (final f in findings) {
    if (f.kind != 'replaceable' &&
        !f.kind.startsWith('libmatch') &&
        f.fix == null) continue;
    final tg = targetFor(px, f, byId);
    final deltas = <TestDelta>[];
    for (final file in tests) {
      for (final t in file.tests) {
        final m = mapTest(px, file, t, tg);
        if (m == null) continue;
        deltas.add(classifyTest(px, file, t, m, tg, index, indexStale: stale));
      }
    }
    records.add(DeltaRecord(tg, deltas));
  }
  return TestsDeltaResult(
    records,
    testsFound: tests.fold<int>(0, (a, f) => a + f.tests.length),
    indexStale: stale,
    indexMembers: index.members.length,
  );
}
