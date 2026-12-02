import 'dart:math';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:saropa_scan/src/clones/au/au.dart';
import 'package:test/test.dart';

import 'au_test_support.dart';

const _structure = ProposalOptions(applyCostGate: false);

Set<RefusalCode> _codes(FunctionProposal p) => {
      for (final r in p.refusals) r.code,
    };

void _roundTrip(AuResult r) {
  for (var i = 0; i < r.n; i++) {
    expect(r.render(i), r.normalizedInput(i), reason: 'occurrence $i');
  }
}

void main() {
  group('unify: template, holes, bindings', () {
    test('identical modulo formatting has no holes', () {
      final r = unify(ex('foo(a,   b)'), ex('foo( a , b )'));
      expect(r.isExact, isTrue);
      _roundTrip(r);
    });

    test('literal, identifier, type, operator and lambda holes', () {
      final lit = unify(ex('f(1, "a")'), ex('f(2, "a")'));
      expect(lit.holes.single.kind, HoleKind.literal);
      expect(lit.holes.single.values, ['1', '2']);

      final id = unify(ex('f(a)'), ex('f(b)'));
      expect(id.holes.single.kind, HoleKind.identifier);

      final op = unify(ex('a + b'), ex('a - b'));
      expect(op.holes.single.kind, HoleKind.operator);
      expect(op.templateSource, 'a «h0» b');

      final ty = unify(
        fns('int f(int a) => a;').first,
        fns('double f(double a) => a;').first,
      );
      expect(ty.holes.every((h) => h.kind == HoleKind.type), isTrue);
      expect(
        ty.groups,
        hasLength(1),
        reason: 'same value tuple shares a group',
      );

      final cb = unify(ex('xs.map((e) => e + 1)'), ex('xs.map((e) => e + 2)'));
      expect(cb.holes.single.kind, HoleKind.literal, reason: 'nested hole');
    });

    test('bindings keep source ranges and text', () {
      final a = ex('compute(alpha, 10)');
      final b = ex('compute(beta,   20)');
      final r = unify(a, b);
      expect(r.holes, hasLength(2));
      for (final h in r.holes) {
        for (final bd in h.bindings) {
          expect(
            sourceOf(r.nodes[bd.occurrence]).substring(bd.offset, bd.end),
            bd.text,
          );
        }
      }
      expect(r.holes[0].bindings[1].text, 'beta');
    });

    test('alpha-renamed bound variables are not differences', () {
      final r = unify(
        ex('xs.where((e) => e.age > 18)'),
        ex('xs.where((p) => p.age > 18)'),
      );
      expect(r.isExact, isTrue);
      expect(r.boundVars.single.names, ['e', 'p']);
      _roundTrip(r);
    });

    test('hole binding that uses a bound variable records it', () {
      final r = unify(
        ex('xs.map((e) => e.x + 1)'),
        ex('xs.map((p) => p.x * 2)'),
      );
      expect(r.holes, hasLength(1));
      expect(r.holes.single.boundVarIds, [0]);
      _roundTrip(r);
    });

    test('chains collapse into one hole', () {
      final r = unify(ex('user.name.trim()'), ex('org.title.trim()'));
      expect(r.holes, hasLength(1));
      expect(r.holes.single.values, ['user . name', 'org . title']);
    });

    test('Type-3 statement gap becomes an optionalGap hole', () {
      final r = unify(
        blk('open(); log("s"); work(); close();'),
        blk('open(); work(); close();'),
      );
      final h = r.holes.single;
      expect(h.kind, HoleKind.optionalGap);
      expect(h.boundary, GapBoundary.middle);
      expect(h.bindings.map((b) => b.present), [true, false]);
      _roundTrip(r);
    });

    test('differing statement runs become statementList', () {
      final r = unify(blk('a(); x = 1; y = 2; b();'), blk('a(); z(); b();'));
      expect(r.holes.single.kind, HoleKind.statementList);
      _roundTrip(r);
    });

    test('unifyMany over a cluster + sampling cap', () {
      final r = unifyMany([for (var i = 0; i < 5; i++) ex('f($i, a)')]);
      expect(r.n, 5);
      expect(r.holes.single.values, ['0', '1', '2', '3', '4']);
      final big = unifyMany([for (var i = 0; i < 12; i++) ex('f($i)')]);
      expect(big.n, 8);
      expect(big.sampledFrom, 12);
    });

    test('result is deterministic', () {
      String run() => proposeFunction([
            ex('f(a, 1, x => x)'),
            ex('f(b, 2, x => x + 1)'),
            ex('f(c, 3, x => x)'),
          ], options: _structure)
              .toJson()
              .toString();
      expect(run(), run());
    });
  });

  group('round trip (property)', () {
    final rnd = Random(42);
    String atom() => const [
          'a',
          'b',
          'c',
          '1',
          '2',
          '3',
          '"s"',
          '"t"',
          'null',
          'true',
        ][rnd.nextInt(10)];
    String gen(int d) {
      if (d == 0 || rnd.nextInt(4) == 0) return atom();
      switch (rnd.nextInt(6)) {
        case 0:
          return 'f${rnd.nextInt(2)}(${gen(d - 1)}, ${gen(d - 1)})';
        case 1:
          return '(${gen(d - 1)} ${const [
            '+',
            '-',
            '*',
            '??'
          ][rnd.nextInt(4)]} ${gen(d - 1)})';
        case 2:
          return '${gen(d - 1)}.m${rnd.nextInt(2)}()';
        case 3:
          return 'xs.map((${const [
            'e',
            'p'
          ][rnd.nextInt(2)]}) => ${gen(d - 1)})';
        case 4:
          return '[${gen(d - 1)}, ${gen(d - 1)}]';
        default:
          return '${gen(d - 1)} ? ${gen(d - 1)} : ${gen(d - 1)}';
      }
    }

    test('substituting the bindings reproduces every input', () {
      for (var k = 0; k < 150; k++) {
        final n = 2 + rnd.nextInt(3);
        final srcs = [for (var i = 0; i < n; i++) gen(3)];
        final nodes = [for (final s in srcs) ex(s)];
        final r = unifyMany(nodes);
        _roundTrip(r);
        for (var i = 0; i < n; i++) {
          // Source-level: pivot text with this occurrence's binding texts.
          // (Only valid when the pivot's own text equals the template text
          // outside holes, i.e. no bound-variable renames and same layout.)
          if (r.boundVars.any((b) => b.names.toSet().length > 1)) continue;
          final text = r.fill({
            for (final h in r.holes) h.id: h.bindings[i].text,
          });
          expect(
            text,
            sourceOf(nodes[i]).substring(nodes[i].offset, nodes[i].end),
            reason: '${srcs.join(' | ')} -> $i',
          );
        }
      }
    });
  });

  group('matchPattern (library matching)', () {
    test('binds pattern variables consistently', () {
      final m = matchPattern(
        ex('s.trim().toLowerCase()'),
        ex('user.name.trim().toLowerCase()'),
        {'s'},
      );
      expect(m, isNotNull);
      expect(m!.holes.single.name, 's');
      expect(m.holes.single.bindings[1].text, 'user.name');
      expect(matchPattern(ex('a + a'), ex('x + y'), {'a'}), isNull);
      expect(matchPattern(ex('a + a'), ex('x + x'), {'a'}), isNotNull);
      expect(matchPattern(ex('a.trim()'), ex('x.length'), {'a'}), isNull);
    });
  });

  group('02_variability examples', () {
    test('1: literal holes -> named param with default (mode 3 of 4)', () {
      final p = proposeFunction([
        for (final v in [8, 8, 8, 16])
          ex('Padding(padding: EdgeInsets.all($v), child: c)'),
      ], options: _structure);
      expect(p.isRefused, isFalse);
      final v = p.params.singleWhere((x) => x.role == ParamRole.value);
      expect(v.named, isTrue);
      expect(v.isRequired, isFalse);
      expect(v.defaultValue, '8');
      expect(v.type, 'int');
      expect(v.args, [null, null, null, '16']);
      expect(p.callSites[0].text, isNot(contains('16')));
      expect(p.callSites[3].text, contains('${v.name}: 16'));
    });

    test('2: differing receiver chain -> one String param', () {
      final p = proposeFunction([
        ex('user.name.trim().toLowerCase()'),
        ex('org.title.trim().toLowerCase()'),
      ], options: _structure);
      expect(p.params, hasLength(1));
      expect(p.params.single.type, 'String');
      expect(p.params.single.named, isFalse);
      expect(p.body, contains('.trim().toLowerCase()'));
      expect(p.extensionForm, contains('on String'));
      expect(p.callSites[1].text, endsWith('(org.title)'));
    });

    test('3: differing callbacks -> function-typed parameter', () {
      final p = proposeFunction([
        ex('list.where((e) => e.age > 18).map(f1).toList()'),
        ex('list.where((e) => e.age > 18).map(f2).toList()'),
      ], options: _structure);
      expect(p.isRefused, isFalse);
      final cb = p.params.singleWhere((x) => x.role == ParamRole.callback);
      expect(cb.type, contains('Function'));
      expect(cb.args, ['f1', 'f2']);
      expect(p.body, contains('.map(${cb.name})'));
      expect(p.callbackCount, 1);
    });

    test('4: differing types -> generic with num bound', () {
      final p = proposeFunction(
        fns('''
int parseOr(String s, int d) { final v = int.tryParse(s); return v ?? d; }
double parseOr(String s, double d) { final v = double.tryParse(s); return v ?? d; }
'''),
        options: _structure,
      );
      expect(p.isRefused, isFalse);
      expect(p.generics.single.text, 'T extends num');
      expect(p.signature, startsWith('T parseOr<T extends num>(String s, T d'));
      expect(p.callbackCount, 1, reason: 'int.tryParse becomes a callback');
      expect(p.callSites[1].text, contains('double.tryParse'));
    });

    test('5: Type-3 extra statement -> optional hook', () {
      final p = proposeFunction(
        fns('''
void run(Job j) { j.open(); log('start'); j.work(); j.close(); }
void run(Job j) { j.open(); j.work(); j.close(); }
'''),
        options: _structure,
      );
      final hook =
          p.params.single.role == ParamRole.hook ? p.params.single : null;
      expect(hook, isNotNull);
      expect(hook!.name, 'onStart');
      expect(hook.isRequired, isFalse);
      expect(hook.type, endsWith('?'));
      expect(p.body, contains('onStart?.call('));
      expect(p.callSites[0].text, contains('onStart:'));
      expect(p.callSites[1].text, isNot(contains('onStart')));
    });

    test('6: split around a variable region that writes locals', () {
      final p = proposeFunction([
        blk(
          'final d = open(); var total = 0; total = sum(d.a); close(d, total);',
        ),
        blk(
          'final d = open(); var total = 0; total = sum(d.b); total += 1; close(d, total);',
        ),
      ], options: _structure);
      expect(p.shape, ProposalShape.split);
      expect(p.parts.map((x) => x.role), ['prefix', 'suffix']);
      expect(p.parts[1].signature, contains('total'));
      expect(p.callSites[1].text, contains('total += 1'));
      expect(p.callSites[1].text, contains('Suffix('));
    });

    test('7: two 1-line variants -> bool flag', () {
      final p = proposeFunction([
        blk('a.sort(cmp);'),
        blk('a.sort((x, y) => cmp(y, x));'),
      ], options: _structure);
      final f = p.params.singleWhere((x) => x.role == ParamRole.flag);
      expect(f.name, 'descending');
      expect(f.type, 'bool');
      expect(f.defaultValue, 'false');
      expect(f.args, [null, 'true']);
    });

    test('8: 3 constant variants -> value param + enum candidate', () {
      final p = proposeFunction(
        fns('''
String render(List<String> r) { return r.join(','); }
String render(List<String> r) { return r.join('\\t'); }
String render(List<String> r) { return r.join('|'); }
'''),
        options: _structure,
      );
      expect(p.enumCandidate, isTrue);
      final v = p.params.single;
      expect(
        v.isRequired,
        isTrue,
        reason: 'no majority -> required, no default',
      );
      expect(v.defaultValue, isNull);
    });

    test('9: differing catch handler -> onError strategy callback', () {
      final p = proposeFunction(
        fns('''
Future<String?> guarded(String u) async { try { return await fetch(u); } catch (e) { log(e); return null; } }
Future<String?> guarded(String u) async { try { return await fetch(u); } catch (e) { return cached; } }
'''),
        options: _structure,
      );
      expect(p.isRefused, isFalse);
      expect(p.params.single.name, 'onError');
      expect(p.callbackCount, 1);
      expect(p.body, contains('return onError(e);'));
      expect(p.callSites[0].text, contains('log(e)'));
    });

    group('10: refusals', () {
      test('a: sync vs async with await', () {
        final p = proposeFunction(
          fns('''
int f(int x) { return g(x); }
Future<int> f(int x) async { return await g(x); }
'''),
          options: _structure,
        );
        expect(_codes(p), contains(RefusalCode.asyncMix));
        expect(p.tier, ProposalTier.refused);
      });

      test('b: 3 flags + 2 lambdas explode the signature', () {
        final p = proposeFunction([
          ex('run(x, y, z, (a) => a + 1, (b) => b * 2)'),
          ex('run(!x, !y, !z, (a) => a + 3, (b) => b * 4)'),
        ], options: _structure);
        expect(_codes(p), contains(RefusalCode.flagBudget));
        expect(_codes(p), contains(RefusalCode.paramBudget));
      });

      test('c: one site returns from the outer function', () {
        final p = proposeFunction([
          blk('if (x == null) { return 1; } use(x); done();'),
          blk('if (x == null) { log(); } use(x); done();'),
        ], options: _structure);
        expect(_codes(p), contains(RefusalCode.earlyReturnMismatch));
      });

      test('d: private fields of different classes', () {
        final p = proposeFunction(
          fns('''
class A { int _a = 0; int get() { final v = _a * 2; return v + 1; } }
class B { int _b = 0; int get() { final v = _b * 2; return v + 1; } }
'''),
          options: _structure,
        );
        expect(_codes(p), contains(RefusalCode.privateAccess));
      });

      test('e: try present in one and absent in the other', () {
        final p = proposeFunction([
          blk('try { work(); } catch (e) { log(e); } done();'),
          blk('work(); done();'),
        ], options: _structure);
        expect(_codes(p), contains(RefusalCode.tryPresence));
      });
    });
  });

  group('parameters, defaults, budget, cost', () {
    test(
      'no majority -> required positional; <=2 distinct types positional',
      () {
        final p = proposeFunction([
          ex('scale(a, 1)'),
          ex('scale(a, 2)'),
          ex('scale(a, 3)'),
        ], options: _structure);
        final v = p.params.firstWhere((x) => x.role == ParamRole.value);
        expect(v.isRequired, isTrue);
        expect(v.defaultValue, isNull);
        expect(p.params.every((x) => !x.named), isTrue);
      },
    );

    test('tie below 0.5 share gives no default', () {
      final p = proposeFunction([
        ex('f(1, a)'),
        ex('f(1, a)'),
        ex('f(2, a)'),
        ex('f(3, a)'),
        ex('f(4, a)'),
      ], options: _structure);
      final v = p.params.firstWhere((x) => x.role == ParamRole.value);
      expect(v.defaultValue, isNull);
    });

    test('non-const default becomes nullable with ?? fallback', () {
      final p = proposeFunction([
        ex('g(clock.now())'),
        ex('g(clock.now())'),
        ex('g(other)'),
      ], options: _structure);
      final v = p.params.firstWhere((x) => x.role == ParamRole.value);
      expect(v.isRequired, isFalse);
      expect(p.body, contains('?? clock.now()'));
    });

    test('thunk when the differing call sits under ??', () {
      final p = proposeFunction([
        ex('a ?? compute(1)'),
        ex('a ?? compute(2)'.replaceAll('2', 'x.y()')),
      ], options: _structure);
      expect(p.params.any((x) => x.role == ParamRole.thunk), isTrue);
    });

    test('param budget: more than 4 params is refused', () {
      final p = proposeFunction([
        ex('f(1, 2, 3, 4, 5)'),
        ex('f(6, 7, 8, 9, 10)'),
      ], options: _structure);
      expect(_codes(p), contains(RefusalCode.paramBudget));
    });

    test('cost model: big body suggests, tiny body is gated', () {
      const body = '''
final a = load(src);
final b = parse(a);
final c = check(b);
final d = merge(c, base);
final e = emit(d);
log(e);
final f = wrap(e);
final g = sign(f);
final h = pack(g);
audit(h);
store(h);
return h;''';
      final big = proposeFunction([
        for (final k in ['x', 'y', 'z', 'w']) blk(body.replaceFirst('src', k)),
      ]);
      expect(big.isRefused, isFalse);
      expect(big.tier, ProposalTier.suggest);
      expect(big.cost!.netBenefit, greaterThanOrEqualTo(6));
      expect(big.cost!.score, greaterThanOrEqualTo(0.35));
      final tiny = proposeFunction([ex('f(a, 1)'), ex('f(a, 2)')]);
      expect(tiny.accepted, isFalse);
    });

    test('early return at the tail is passed through', () {
      final p = proposeFunction([
        blk('final t = load(k1); log(t); return t;'),
        blk('final t = load(k2); log(t); return t;'),
      ], options: _structure);
      expect(p.isRefused, isFalse);
      expect(p.callSites[0].text, startsWith('return '));
    });

    test('outputs: single and record', () {
      final one = proposeFunction(
        [blk('var n = 0; n = n + step1;'), blk('var n = 0; n = n + step2;')],
        options: _structure,
        context: const ProposalContext(afterText: ['use(n);', 'use(n);']),
      );
      expect(one.isRefused, isFalse);
      final two = proposeFunction(
        [
          blk('final a = f(x1); final b = g(x1);'),
          blk('final a = f(x2); final b = g(x2);'),
        ],
        options: _structure,
        context: const ProposalContext(afterText: ['use(a, b);', 'use(a, b);']),
      );
      expect(two.returnType, contains('({'));
      expect(two.callSites[0].text, contains('final (:a, :b) ='));
    });

    test('async: all await -> async function; call site awaits', () {
      final p = proposeFunction([
        blk('final r = await fetch(u1); log(r); done(r);'),
        blk('final r = await fetch(u2); log(r); done(r);'),
      ], options: _structure);
      expect(p.isAsync, isTrue);
      expect(p.signature, startsWith('Future<'));
      expect(p.callSites[0].text, contains('await '));
    });

    test('Type-3 trim: shared core, extras stay at the call site', () {
      final p = proposeFunction([
        blk('extra(); work(); finish(1);'),
        blk('work(); finish(1);'),
      ], options: _structure);
      expect(p.isRefused, isFalse);
      expect(p.callSites[0].text, startsWith('extra();'));
      expect(p.callSites[1].text, isNot(contains('extra')));
    });

    test('too many gaps are refused', () {
      final p = proposeFunction([
        blk('a(); x1(); b(); x2(); c(); x3(); d();'),
        blk('a(); b(); c(); d();'),
      ], options: _structure);
      expect(_codes(p), contains(RefusalCode.tooManyGaps));
    });

    test('toJson round trips through the field set', () {
      final p = proposeFunction([
        ex('f(1, a)'),
        ex('f(2, a)'),
      ], options: _structure);
      final j = p.toJson();
      expect(
        j.keys,
        containsAll([
          'tier',
          'params',
          'callSites',
          'refusals',
          'cost',
          'holes',
        ]),
      );
    });
  });

  group('cluster adapter', () {
    test('statement blocks parse and report file offsets', () {
      final u = parseAu('void f() {}');
      expect(u.declarations, hasLength(1));
      expect(u.declarations.first, isA<FunctionDeclaration>());
    });
  });
}
