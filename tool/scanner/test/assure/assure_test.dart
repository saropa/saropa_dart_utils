@Tags(['slow', 'exec'])
library;

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:saropa_scan/src/assure/assure.dart';
import 'package:saropa_scan/src/assure/ast_util.dart';
import 'package:saropa_scan/src/assure/differential.dart';
import 'package:saropa_scan/src/assure/inline.dart';
import 'package:test/test.dart';

late Directory proj;

void main() {
  setUpAll(() {
    proj = Directory.systemTemp.createTempSync('assure_test_');
    File(
      p.join(proj.path, 'pubspec.yaml'),
    ).writeAsStringSync('name: probe\nenvironment:\n  sdk: ">=3.5.0 <4.0.0"\n');
    Directory(p.join(proj.path, 'lib')).createSync();
  });
  tearDownAll(() => proj.deleteSync(recursive: true));

  /// Builds a request over a real file inside the temp project.
  AssureRequest mk(
    String file,
    String snippet,
    String replacement, {
    String? util,
    bool resolve = true,
    bool allowExec = false,
    DifferentialRunner? runner,
  }) {
    final String path = p.join(proj.path, 'lib', 'a.dart');
    File(path).writeAsStringSync(file);
    final int s = file.indexOf(snippet);
    expect(s, greaterThanOrEqualTo(0), reason: 'snippet must occur in file');
    return AssureRequest(
      source: file,
      start: s,
      end: s + snippet.length,
      replacement: replacement,
      utilSource: util,
      filePath: path,
      projectRoot: proj.path,
      resolve: resolve,
      allowExec: allowExec,
      differentialRunner: runner,
    );
  }

  const String isBlankUtil = 'bool isBlank(String s) => s.trim().isEmpty;';
  const String base = '$isBlankUtil\n';

  group('labels', () {
    test('PROVEN: identical modulo renaming and calling convention', () async {
      final Assurance a = await assess(
        mk(
          '${base}bool f(String name) => name.trim().isEmpty;\n',
          'name.trim().isEmpty',
          'isBlank(name)',
          util: isBlankUtil,
        ),
      );
      expect(a.label, AssuranceLabel.proven, reason: a.toJson().toString());
      expect(a.safety, 'safe');
      expect(
        a.layers.firstWhere((LayerResult l) => l.layer == 'L1').status,
        LayerStatus.passed,
      );
    });

    test('PROVEN with a literal hole argument', () async {
      const String util = "String pad(String s, int n) => s.padLeft(n, '0');";
      final Assurance a = await assess(
        mk(
          "$util\nString f(String v) => v.padLeft(5, '0');\n",
          "v.padLeft(5, '0')",
          'pad(v, 5)',
          util: util,
        ),
      );
      expect(a.label, AssuranceLabel.proven, reason: a.toJson().toString());
    });

    test(
      'VERIFIED: negated equality rewrite (R3) is documented evidence',
      () async {
        const String util = 'bool differ(Object? a, Object? b) => a != b;';
        final Assurance a = await assess(
          mk(
            '$util\nbool f(int x, int y) => !(x == y);\n',
            '!(x == y)',
            'differ(x, y)',
            util: util,
          ),
        );
        expect(a.label, AssuranceLabel.verified, reason: a.toJson().toString());
        expect(
          a.layers.firstWhere((LayerResult l) => l.layer == 'L1').reason,
          contains('R3'),
        );
        expect(a.safety, 'safe');
      },
    );

    test('VERIFIED (L1 level): tail return vs expression body, R1', () {
      final UtilSig u = parseUtil(isBlankUtil)!;
      final RoundTrip rt = roundTrip(
        const AssureRequest(
          source: 'return name.trim().isEmpty;',
          start: 0,
          end: 26,
          replacement: 'isBlank(name)',
        ),
        u,
      );
      expect(rt.result.cap, AssuranceLabel.verified);
      expect(rt.rules, contains('R1:tail-return'));
    });

    test('VERIFIED (L1 level): pure single-use temp inline, R4', () {
      final UtilSig u = parseUtil('int dbl(int x) => x * 2;')!;
      const String orig = 'final t = items.length; return t * 2;';
      final RoundTrip rt = roundTrip(
        const AssureRequest(
          source: orig,
          start: 0,
          end: orig.length,
          replacement: 'dbl(items.length)',
        ),
        u,
      );
      expect(rt.result.cap, AssuranceLabel.verified, reason: rt.result.reason);
      expect(rt.rules.join(), contains('R4'));
    });

    test('REVIEW: L1 differs and no L4/L5 evidence', () async {
      final Assurance a = await assess(
        mk(
          '${base}bool f(String n) => n.isEmpty || n.trim().isEmpty;\n',
          'n.isEmpty || n.trim().isEmpty',
          'isBlank(n)',
          util: isBlankUtil,
        ),
      );
      expect(a.label, AssuranceLabel.review, reason: a.toJson().toString());
      expect(a.safety, 'review');
    });

    test('TESTED: L1 differs but L4 passes (only with allowExec)', () async {
      var called = 0;
      Future<DifferentialOutcome> runner(AssureRequest r) async {
        called++;
        return const DifferentialOutcome(cases: 200, mismatches: 0);
      }

      final String file =
          '${base}bool f(String n) => n.isEmpty || n.trim().isEmpty;\n';
      final Assurance off = await assess(
        mk(
          file,
          'n.isEmpty || n.trim().isEmpty',
          'isBlank(n)',
          util: isBlankUtil,
          runner: runner,
        ),
      );
      expect(called, 0, reason: 'never execute without allowExec');
      expect(off.label, AssuranceLabel.review);
      expect(
        off.layers.firstWhere((LayerResult l) => l.layer == 'L4').status,
        LayerStatus.skipped,
      );
      final Assurance on = await assess(
        mk(
          file,
          'n.isEmpty || n.trim().isEmpty',
          'isBlank(n)',
          util: isBlankUtil,
          allowExec: true,
          runner: runner,
        ),
      );
      expect(called, 1);
      expect(on.label, AssuranceLabel.tested, reason: on.toJson().toString());
    });

    test('UNSAFE: L4 mismatch', () async {
      final Assurance a = await assess(
        mk(
          '${base}bool f(String n) => n.isEmpty;\n',
          'n.isEmpty',
          'isBlank(n)',
          util: isBlankUtil,
          allowExec: true,
          runner: (AssureRequest r) async => const DifferentialOutcome(
            cases: 40,
            mismatches: 3,
            counterexample: 'args=(" ")',
          ),
        ),
      );
      expect(a.label, AssuranceLabel.unsafe);
      expect(a.safety, 'unsafe');
    });

    test('UNSAFE: L5 newly failing test', () async {
      final Assurance a = await assess(
        AssureRequest(
          source: 'x',
          start: 0,
          end: 1,
          replacement: 'y',
          runProjectTests: true,
          testRunner: (AssureRequest r) async => const TestOutcome(
            selected: <String>['t'],
            baselineFailures: <String>[],
            newFailures: <String>['boom'],
            covered: true,
          ),
        ),
      );
      expect(a.label, AssuranceLabel.unsafe);
    });
  });

  group('L4 default runner (sandboxed, opt-in)', () {
    test(
        'finds the counterexample for a wrong replacement and agrees for a right one',
        () async {
      AssureRequest r(String repl) => AssureRequest(
            source: 's.trim().isEmpty',
            start: 0,
            end: 16,
            replacement: repl,
            freeVarTypes: const <String, String>{'s': 'String'},
            allowExec: true,
          );
      final DifferentialOutcome bad = await defaultDifferentialRunner(
        r('s.isEmpty'),
      );
      expect(bad.mismatches, greaterThan(0));
      final DifferentialOutcome ok = await defaultDifferentialRunner(
        r('s.trim().isEmpty'),
      );
      expect(ok.mismatches, 0);
      expect(ok.cases, greaterThanOrEqualTo(kMinDifferentialCases));
    });
  });

  group('hazards', () {
    test(
        'eager evaluation of a lazily evaluated side-effecting operand is UNSAFE',
        () async {
      const String util = 'bool both(bool a, bool b) => a && b;';
      final Assurance a = await assess(
        mk(
          '$util\nbool ready() => true;\nbool go() => true;\nbool f() => ready() && go();\n',
          'ready() && go()',
          'both(ready(), go())',
          util: util,
        ),
      );
      expect(a.label, AssuranceLabel.unsafe, reason: a.toJson().toString());
      expect(
        a.hazards.map((Hazard h) => h.id),
        anyOf(contains('eager-vs-lazy'), contains('eager-operand')),
      );
    });

    test(
        'double evaluation of a side-effecting argument needs a temp => REVIEW',
        () async {
      const String util = 'int twice(int x) => x + x;';
      final Assurance a = await assess(
        mk(
          '$util\nint n = 0;\nint next() => n++;\nint f() => next() + next();\n',
          'next() + next()',
          'twice(next())',
          util: util,
        ),
      );
      expect(
        a.label.index,
        lessThanOrEqualTo(AssuranceLabel.review.index),
        reason: a.toJson().toString(),
      );
      expect(a.hazards.map((Hazard h) => h.id), contains('double-eval'));
      final UtilSig u = parseUtil(util)!;
      final RoundTrip rt = roundTrip(
        const AssureRequest(
          source: 'next() + next()',
          start: 0,
          end: 15,
          replacement: 'twice(next())',
        ),
        u,
      );
      expect(rt.tempBound, <String>['x']);
    });

    test('pure argument used twice is plain substitution (PROVEN at L1)', () {
      final UtilSig u = parseUtil('int twice(int x) => x + x;')!;
      final RoundTrip rt = roundTrip(
        const AssureRequest(
          source: 'a.length + a.length',
          start: 0,
          end: 19,
          replacement: 'twice(a.length)',
        ),
        u,
      );
      expect(rt.result.cap, AssuranceLabel.proven, reason: rt.result.reason);
    });

    test('lost null promotion => REVIEW', () async {
      const String util = 'bool isNull(String? s) => s == null;';
      const String file =
          'int f(String? s) {\n  if (s == null) return 0;\n  return s.length;\n}\n$util\n';
      final Assurance a = await assess(
        mk(file, 's == null', 'isNull(s)', util: util),
      );
      expect(
        a.hazards.map((Hazard h) => h.id),
        contains('lost-null-promotion'),
      );
      expect(a.label, AssuranceLabel.review, reason: a.toJson().toString());
    });

    test('await inside => REVIEW', () async {
      const String file =
          'Future<int> load(int i) async => i;\nFuture<int> f() async {\n  return await load(1);\n}\n';
      final Assurance a = await assess(
        mk(
          file,
          'await load(1)',
          'await load(1)',
          util: 'Future<int> g(int i) async => i;',
        ),
      );
      expect(a.hazards.map((Hazard h) => h.id), contains('await'));
      expect(a.label.index, lessThanOrEqualTo(AssuranceLabel.review.index));
    });

    test(
        'closure over C-style loop variable => UNSAFE; for-in => REVIEW at most',
        () async {
      const String file =
          'void add(List<Function> l, Function f) => l.add(f);\nvoid f(List<Function> fs) {\n  for (var i = 0; i < 3; i++) {\n    fs.add(() => i);\n  }\n}\n'
          'void g(List<Function> fs, List<int> xs) {\n  for (final x in xs) {\n    fs.add(() => x);\n  }\n}\n';
      final Assurance a = await assess(
        mk(file, 'fs.add(() => i);', 'add(fs, () => i);'),
      );
      expect(a.label, AssuranceLabel.unsafe, reason: a.toJson().toString());
      final Assurance b = await assess(
        mk(file, 'fs.add(() => x);', 'add(fs, () => x);'),
      );
      expect(b.hazards.map((Hazard h) => h.id), contains('closure-loop-var'));
      expect(b.label.index, lessThanOrEqualTo(AssuranceLabel.review.index));
    });

    test(
      'write to outer variable that the replacement does not perform => UNSAFE',
      () async {
        final Assurance a = await assess(
          mk(
            'int total = 0;\nvoid f(int x) {\n  total += x;\n}\nvoid add(int x) {}\n',
            'total += x;',
            'add(x);',
          ),
        );
        expect(a.label, AssuranceLabel.unsafe, reason: a.toJson().toString());
      },
    );

    test('escaping break/continue => UNSAFE', () async {
      final Assurance a = await assess(
        mk(
          'void f(List<int> xs) {\n  for (final x in xs) {\n    if (x > 1) continue;\n  }\n}\n',
          'if (x > 1) continue;',
          'skip(x);',
          resolve: false,
        ),
      );
      expect(a.label, AssuranceLabel.unsafe);
    });

    test('widening int -> num changes the static type => UNSAFE', () async {
      const String util = 'num id(num x) => x;';
      final Assurance a = await assess(
        mk('$util\nint f(int v) => v;\n', 'v;', 'id(v);', util: util),
      );
      expect(a.label.index, lessThanOrEqualTo(AssuranceLabel.review.index));
    });

    test('new type error from the replacement => UNSAFE (undefined)', () async {
      final Assurance a = await assess(
        mk('int f(int v) => v;\n', 'v;', 'nope(v);'),
      );
      expect(a.label, AssuranceLabel.unsafe, reason: a.toJson().toString());
    });
  });

  group('min-merge: unavailable layers never raise a label', () {
    test(
        'everything unresolved/skipped caps at REVIEW even for a perfect round trip',
        () async {
      final Assurance a = await assess(
        mk(
          '${base}bool f(String name) => name.trim().isEmpty;\n',
          'name.trim().isEmpty',
          'isBlank(name)',
          util: isBlankUtil,
          resolve: false,
        ),
      );
      expect(a.label.index, lessThanOrEqualTo(AssuranceLabel.review.index));
      expect(
        a.layers.firstWhere((LayerResult l) => l.layer == 'L2').status,
        LayerStatus.skipped,
      );
    });

    test(
        'combine: skipped L4/L5 cannot lift REVIEW; passing L4 lifts only to TESTED',
        () {
      const LayerResult l1bad = LayerResult(
        layer: 'L1',
        status: LayerStatus.failed,
        cap: AssuranceLabel.review,
        reason: 'diff',
      );
      const LayerResult l2ok = LayerResult(
        layer: 'L2',
        status: LayerStatus.passed,
        cap: AssuranceLabel.proven,
        reason: 'ok',
      );
      const LayerResult skipped = LayerResult(
        layer: 'L4',
        status: LayerStatus.skipped,
        cap: AssuranceLabel.proven,
        reason: 'n/a',
      );
      const LayerResult l4ok = LayerResult(
        layer: 'L4',
        status: LayerStatus.passed,
        cap: AssuranceLabel.tested,
        reason: 'ok',
      );
      expect(
        combine(
          l1: l1bad,
          l2: l2ok,
          hazards: const <Hazard>[],
          l4: skipped,
          l5: skipped,
        ),
        AssuranceLabel.review,
      );
      expect(
        combine(l1: l1bad, l2: l2ok, hazards: const <Hazard>[], l4: l4ok),
        AssuranceLabel.tested,
      );
      const LayerResult l1ok = LayerResult(
        layer: 'L1',
        status: LayerStatus.passed,
        cap: AssuranceLabel.proven,
        reason: 'eq',
      );
      const LayerResult l2skip = LayerResult(
        layer: 'L2',
        status: LayerStatus.skipped,
        cap: AssuranceLabel.review,
        reason: 'no project',
      );
      expect(
        combine(l1: l1ok, l2: l2skip, hazards: const <Hazard>[]),
        AssuranceLabel.review,
      );
      expect(
        combine(l1: l1ok, l2: l2ok, hazards: const <Hazard>[]),
        AssuranceLabel.proven,
      );
      expect(
        combine(
          l1: l1ok,
          l2: l2ok,
          hazards: const <Hazard>[Hazard('x', HazardSeverity.unknown, 'u')],
        ),
        AssuranceLabel.tested,
      );
      expect(
        combine(
          l1: l1ok,
          l2: l2ok,
          hazards: const <Hazard>[Hazard('x', HazardSeverity.note, 'n')],
        ),
        AssuranceLabel.verified,
      );
    });

    test('unknown (benign-unknown) hazard caps TESTED, never above', () {
      const LayerResult l1ok = LayerResult(
        layer: 'L1',
        status: LayerStatus.passed,
        cap: AssuranceLabel.proven,
        reason: 'eq',
      );
      const LayerResult l2ok = LayerResult(
        layer: 'L2',
        status: LayerStatus.passed,
        cap: AssuranceLabel.proven,
        reason: 'ok',
      );
      expect(AssuranceLabel.values.map((AssuranceLabel e) => e.index), <int>[
        0,
        1,
        2,
        3,
        4,
      ]);
      expect(
        combine(
          l1: l1ok,
          l2: l2ok,
          hazards: const <Hazard>[Hazard('u', HazardSeverity.unknown, 'u')],
        ).index,
        lessThanOrEqualTo(AssuranceLabel.tested.index),
      );
    });
  });

  group('mutation: a flipped operator never stays PROVEN', () {
    for (final String bad in <String>[
      's.trim().isNotEmpty',
      's.trim().length == 0',
      's.isEmpty',
    ]) {
      test(bad, () async {
        final String util = 'bool isBlank(String s) => $bad;';
        final Assurance a = await assess(
          mk(
            '$util\nbool f(String name) => name.trim().isEmpty;\n',
            'name.trim().isEmpty',
            'isBlank(name)',
            util: util,
          ),
        );
        expect(
          a.label.index,
          lessThan(AssuranceLabel.verified.index),
          reason: a.toJson().toString(),
        );
      });
    }
  });

  group('canonicalisation golden', () {
    test(
        'locals renamed positionally, literals never abstracted, null-first swapped',
        () {
      expect(canonTokens('final t = foo(\'hi\', 5);'), <String>[
        r'$0',
        '=',
        'foo',
        '(',
        "'hi'",
        ',',
        '5',
        ')',
        ';',
      ]);
      expect(canonTokens('null == a')!.join(' '), 'a == null ;');
      expect(canonTokens('x ?? 3.5')!.join(' '), 'x ?? 3.5 ;');
      expect(
        canonTokens('a + 17')!.join(' '),
        isNot(canonTokens('a + 18')!.join(' ')),
      );
    });

    test(
      'hygiene: body local colliding with an argument name is not captured',
      () {
        final UtilSig u = parseUtil('int f(int a) { return a + 1; }')!;
        final UtilSig v = parseUtil(
          'int g(List<int> xs) => xs.map((x) => x + 1).length;',
        )!;
        final RoundTrip rt = roundTrip(
          const AssureRequest(
            source: 'ys.map((x) => x + 1).length',
            start: 0,
            end: 27,
            replacement: 'g(ys)',
          ),
          v,
        );
        expect(rt.result.cap, AssuranceLabel.proven, reason: rt.result.reason);
        final RoundTrip cap = roundTrip(
          const AssureRequest(
            source: 'x.map((x) => x + 1).length',
            start: 0,
            end: 26,
            replacement: 'g(x)',
          ),
          v,
        );
        expect(cap.inlined, contains('_h0_x'));
        expect(u.params.single.name, 'a');
      },
    );

    test('extension getter and implicit this', () {
      const String util = 'bool get isBlank => trim().isEmpty;';
      final UtilSig u = parseUtil(util)!;
      expect(u.isGetter, isTrue);
      final RoundTrip rt = roundTrip(
        const AssureRequest(
          source: 's.trim().isEmpty',
          start: 0,
          end: 16,
          replacement: 's.isBlank',
        ),
        u,
      );
      expect(rt.result.cap, AssuranceLabel.proven, reason: rt.result.reason);
    });
  });

  group('param optimisation', () {
    test(
        'constant column inlined, identical column merged, derived .length dropped',
        () {
      final ParamPlan pl = optimizeParams(<HoleColumn>[
        const HoleColumn('sep', <String>["','", "','", "','"]),
        const HoleColumn(
            'label',
            <String>[
              "'a'",
              "'bb'",
              "'ccc'",
            ],
            type: 'String'),
        const HoleColumn(
            'label2',
            <String>[
              "'a'",
              "'bb'",
              "'ccc'",
            ],
            type: 'String'),
        const HoleColumn('n', <String>['1', '2', '3'], type: 'int'),
      ], statementsSaved: 12);
      expect(
        pl.decisions.firstWhere((ColumnDecision d) => d.column == 0).fate,
        ColumnFate.inlined,
      );
      expect(
        pl.decisions.firstWhere((ColumnDecision d) => d.column == 2).fate,
        ColumnFate.merged,
      );
      final ColumnDecision d = pl.decisions.firstWhere(
        (ColumnDecision d) => d.column == 3,
      );
      expect(d.fate, ColumnFate.derived);
      expect(d.expression, '{}.length');
      expect(pl.params.map((KeptParam k) => k.name), <String>['label']);
      expect(pl.rejected, isFalse, reason: pl.rejectReason);
    });

    test('majority default becomes optional, call sites drop it', () {
      final ParamPlan pl = optimizeParams(<HoleColumn>[
        const HoleColumn('x', <String>['a', 'b', 'c', 'd', 'e'], type: 'int'),
        const HoleColumn(
            'radix',
            <String>[
              '10',
              '10',
              '10',
              '16',
              '10',
            ],
            type: 'int'),
      ], statementsSaved: 10);
      final KeptParam r = pl.params.firstWhere(
        (KeptParam k) => k.name == 'radix',
      );
      expect(r.defaultValue, '10');
      expect(pl.argsPerRow[0][1], isNull);
      expect(pl.argsPerRow[3][1], '16');
    });

    test(
        'boolean flag cluster is penalised; two flags reject with split recommendation',
        () {
      final ParamPlan pl = optimizeParams(<HoleColumn>[
        const HoleColumn('f1', <String>['true', 'false', 'true'], type: 'bool'),
        const HoleColumn(
            'f2',
            <String>[
              'false',
              'false',
              'true',
            ],
            type: 'bool'),
      ], statementsSaved: 20);
      expect(pl.rejected, isTrue);
      expect(pl.rejectReason, contains('split'));
    });

    test('extraction that costs more than it saves is rejected (J > 0)', () {
      final ParamPlan pl = optimizeParams(<HoleColumn>[
        const HoleColumn('a', <String>['1', '2'], type: 'int'),
      ], statementsSaved: 1);
      expect(pl.rejected, isTrue);
      expect(pl.cost, greaterThan(0));
    });

    test('dynamic params are penalised', () {
      final double typed = optimizeParams(<HoleColumn>[
        const HoleColumn('a', <String>['1', '2', '3'], type: 'int'),
      ], statementsSaved: 9)
          .cost;
      final double dyn = optimizeParams(<HoleColumn>[
        const HoleColumn('a', <String>['1', '2', '3'], type: 'dynamic'),
      ], statementsSaved: 9)
          .cost;
      expect(dyn - typed, 4);
    });
  });

  group('finding JSON', () {
    test(
      'applyAssuranceToFinding adds fix.assurance and never upgrades safety',
      () {
        final Assurance a = Assurance(
          label: AssuranceLabel.proven,
          layers: const <LayerResult>[],
          hazards: const <Hazard>[],
        );
        final Map<String, dynamic> f = <String, dynamic>{
          'fix': <String, dynamic>{'safety': 'review', 'replacement': 'x'},
        };
        applyAssuranceToFinding(f, a);
        final Map<String, dynamic> fix = f['fix'] as Map<String, dynamic>;
        expect(fix['safety'], 'review');
        expect(fix['replacement'], 'x');
        expect((fix['assurance'] as Map<String, dynamic>)['label'], 'PROVEN');
        final Map<String, dynamic> g = <String, dynamic>{};
        applyAssuranceToFinding(
          g,
          Assurance(
            label: AssuranceLabel.unsafe,
            layers: const <LayerResult>[],
            hazards: const <Hazard>[Hazard('h', HazardSeverity.hard, 'm')],
          ),
        );
        expect((g['fix'] as Map<String, dynamic>)['safety'], 'unsafe');
        expect(
          ((g['fix'] as Map<String, dynamic>)['assurance']
              as Map<String, dynamic>)['hazards'],
          hasLength(1),
        );
      },
    );
  });
}
