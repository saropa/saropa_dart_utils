/// Parses `*_test.dart` files into per-test units with literal (input, expected) cases.
/// Never executes anything; pure AST work (no resolution).
library;

import 'package:analyzer/dart/analysis/features.dart';
import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';

import 'literals.dart';

/// One `expect(actual, matcher)` reduced to (member, inputs, out).
class UnitCase {
  UnitCase({
    required this.member,
    required this.inputs,
    required this.out,
    required this.line,
    this.callsNames = const <String>{},
  });

  /// Called symbol of the actual expression (null when not a call).
  final String? member;

  /// Receiver (if any) then positional then named args; null = non-literal.
  final List<String>? inputs;

  /// Normalised expectation; null = non-literal.
  final String? out;
  final int line;

  /// Every identifier appearing in the actual expression.
  final Set<String> callsNames;

  bool get isLiteral => member != null && inputs != null && out != null;
}

class ParsedTest {
  ParsedTest({
    required this.title,
    required this.groups,
    required this.kind,
    required this.startLine,
    required this.startCol,
    required this.endLine,
    required this.endCol,
    required this.offset,
    required this.end,
    required this.cases,
    required this.names,
    required this.flags,
  });

  final String title;
  final List<String> groups;

  /// `test` or `testWidgets` (or another registrar name).
  final String kind;
  final int startLine, startCol, endLine, endCol, offset, end;
  final List<UnitCase> cases;

  /// All identifiers used in the body.
  final Set<String> names;

  /// `mock`, `golden`, `widget`, `async`, `branching`, `verify`.
  final Set<String> flags;
}

class ParsedTestFile {
  ParsedTestFile(
    this.path,
    this.source,
    this.imports,
    this.tests, [
    this.declared = const <String>{},
  ]);

  /// Top-level functions declared in the test file itself (shadow imported names).
  final Set<String> declared;
  final String path;
  final String source;
  final List<String> imports;
  final List<ParsedTest> tests;
}

const Set<String> _mockNames = <String>{
  'when',
  'verify',
  'verifyNever',
  'verifyInOrder',
  'mock',
  'any',
  'anyNamed',
  'thenReturn',
  'thenAnswer',
  'thenThrow',
  'registerFallbackValue',
  'captureAny',
  'Mock',
  'Fake',
  'MockClient',
};
const Map<String, String> _throwsNamed = <String, String>{
  'throwsException': 'throws:Exception',
  'throwsArgumentError': 'throws:ArgumentError',
  'throwsStateError': 'throws:StateError',
  'throwsFormatException': 'throws:FormatException',
  'throwsUnsupportedError': 'throws:UnsupportedError',
  'throwsRangeError': 'throws:RangeError',
  'throwsA': 'throws',
};
const Set<String> _predicateIds = <String>{
  'isNotNull',
  'isNotEmpty',
  'isZero',
  'isNaN',
  'isPositive',
  'isNegative',
  'isNonZero',
  'isNonNegative',
  'isNonPositive',
  'isFinite',
  'isInfinite',
  'anything',
  'returnsNormally',
  'isEmpty',
};
const Set<String> _predicateCalls = <String>{
  'contains',
  'startsWith',
  'endsWith',
  'closeTo',
  'hasLength',
  'containsAll',
  'orderedEquals',
  'unorderedEquals',
  'greaterThan',
  'lessThan',
  'greaterThanOrEqualTo',
  'lessThanOrEqualTo',
  'inInclusiveRange',
  'containsPair',
  'isA',
  'isIn',
  'equalsIgnoringCase',
};

ParsedTestFile? parseTestFile(String path, String source) {
  final ParseStringResult res;
  try {
    res = parseString(
      content: source,
      throwIfDiagnostics: false,
      featureSet: FeatureSet.latestLanguageVersion(),
    );
  } on Object {
    return null;
  }
  final lineInfo = res.lineInfo;
  final imports = <String>[
    for (final d in res.unit.directives)
      if (d is ImportDirective && d.uri.stringValue != null) d.uri.stringValue!,
  ];
  final v = _TestVisitor(lineInfo);
  res.unit.accept(v);
  final declared = <String>{
    for (final d in res.unit.declarations)
      if (d is FunctionDeclaration) d.name.lexeme,
  };
  return ParsedTestFile(path, source, imports, v.tests, declared);
}

String _titleOf(Expression e) {
  if (e is SimpleStringLiteral) return e.value;
  if (e is AdjacentStrings)
    return e.strings
        .map((s) => s is SimpleStringLiteral ? s.value : s.toSource())
        .join();
  return e.toSource();
}

class _TestVisitor extends RecursiveAstVisitor<void> {
  _TestVisitor(this.lineInfo);
  final dynamic lineInfo;
  final List<String> _groups = <String>[];
  final List<ParsedTest> tests = <ParsedTest>[];

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final name = node.methodName.name;
    if (node.target == null && (name == 'group' || name == 'testGroup')) {
      final args = node.argumentList.arguments;
      if (args.isNotEmpty) {
        _groups.add(_titleOf(args.first));
        super.visitMethodInvocation(node);
        _groups.removeLast();
        return;
      }
    }
    if (node.target == null &&
        (name == 'test' || name == 'testWidgets' || name == 'testGoldens')) {
      final args = node.argumentList.arguments;
      FunctionExpression? fn;
      for (final a in args) {
        if (a is FunctionExpression) fn = a;
      }
      if (args.isNotEmpty && fn != null) {
        _addTest(node, name, _titleOf(args.first), fn);
        return;
      }
    }
    super.visitMethodInvocation(node);
  }

  void _addTest(
    MethodInvocation call,
    String kind,
    String title,
    FunctionExpression fn,
  ) {
    final b = _BodyScan();
    fn.body.accept(b);
    final flags = <String>{...b.flags};
    if (kind != 'test') flags.add('widget');
    if (fn.body.isAsynchronous) flags.add('async');
    final s = lineInfo.getLocation(call.offset);
    final e = lineInfo.getLocation(call.end);
    tests.add(
      ParsedTest(
        title: title,
        groups: List<String>.of(_groups),
        kind: kind,
        startLine: s.lineNumber as int,
        startCol: s.columnNumber as int,
        endLine: e.lineNumber as int,
        endCol: e.columnNumber as int,
        offset: call.offset,
        end: call.end,
        cases: <UnitCase>[
          for (final x in b.expects)
            _caseOf(x, lineInfo.getLocation(x.offset).lineNumber as int),
        ],
        names: b.names,
        flags: flags,
      ),
    );
  }
}

class _BodyScan extends RecursiveAstVisitor<void> {
  final Set<String> names = <String>{};
  final Set<String> flags = <String>{};
  final List<MethodInvocation> expects = <MethodInvocation>[];

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    names.add(node.name);
    if (_mockNames.contains(node.name) && node.name != 'any') {
      flags.add(
        node.name == 'verify' || node.name == 'verifyNever' ? 'verify' : 'mock',
      );
    }
    if (node.name == 'matchesGoldenFile' ||
        node.name == 'matchesReferenceImage')
      flags.add('golden');
    super.visitSimpleIdentifier(node);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final n = node.methodName.name;
    if (node.target == null &&
        (n == 'expect' || n == 'expectLater') &&
        node.argumentList.arguments.length >= 2) {
      expects.add(node);
    }
    super.visitMethodInvocation(node);
  }

  @override
  void visitForStatement(ForStatement node) {
    flags.add('branching');
    super.visitForStatement(node);
  }

  @override
  void visitIfStatement(IfStatement node) {
    flags.add('branching');
    super.visitIfStatement(node);
  }

  @override
  void visitWhileStatement(WhileStatement node) {
    flags.add('branching');
    super.visitWhileStatement(node);
  }

  @override
  void visitSwitchStatement(SwitchStatement node) {
    flags.add('branching');
    super.visitSwitchStatement(node);
  }

  @override
  void visitConditionalExpression(ConditionalExpression node) {
    flags.add('branching');
    super.visitConditionalExpression(node);
  }

  @override
  void visitAwaitExpression(AwaitExpression node) {
    flags.add('await');
    super.visitAwaitExpression(node);
  }
}

Expression _unwrap(Expression e) {
  var x = e;
  for (;;) {
    if (x is ParenthesizedExpression) {
      x = x.expression;
    } else if (x is AwaitExpression) {
      x = x.expression;
    } else if (x is AsExpression) {
      x = x.expression;
    } else if (x is PostfixExpression && x.operator.lexeme == '!') {
      x = x.operand;
    } else if (x is FunctionExpression) {
      final b = x.body;
      if (b is ExpressionFunctionBody) {
        x = b.expression;
      } else if (b is BlockFunctionBody && b.block.statements.length == 1) {
        final s = b.block.statements.first;
        if (s is ExpressionStatement) {
          x = s.expression;
        } else {
          return x;
        }
      } else {
        return x;
      }
    } else {
      return x;
    }
  }
}

class _Names extends RecursiveAstVisitor<void> {
  final Set<String> out = <String>{};
  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    out.add(node.name);
    super.visitSimpleIdentifier(node);
  }
}

UnitCase _caseOf(MethodInvocation expectCall, int line) {
  final args = expectCall.argumentList.arguments;
  final actual = args[0];
  final matcher = args[1];
  final nv = _Names();
  actual.accept(nv);
  final a = _unwrap(actual);
  String? member;
  List<String>? inputs;
  if (a is MethodInvocation) {
    member = a.methodName.name;
    inputs = _callInputs(a.target, a.argumentList);
  } else if (a is PropertyAccess) {
    member = a.propertyName.name;
    final t = litText(a.target);
    inputs = t == null ? null : <String>[t];
  } else if (a is PrefixedIdentifier) {
    member = a.identifier.name;
    inputs = null;
  } else if (a is SimpleIdentifier) {
    member = a.name;
    inputs = null;
  }
  return UnitCase(
    member: member,
    inputs: inputs,
    out: matcherText(matcher),
    line: line,
    callsNames: nv.out,
  );
}

List<String>? _callInputs(Expression? target, ArgumentList l) {
  final inputs = <String>[];
  if (target != null) {
    final isStatic =
        target is SimpleIdentifier &&
        target.name.isNotEmpty &&
        target.name[0].toUpperCase() == target.name[0] &&
        target.name[0].toLowerCase() != target.name[0];
    if (!isStatic) {
      final t = litText(target);
      if (t == null) return null;
      inputs.add(t);
    }
  }
  final named = <String>[];
  for (final x in l.arguments) {
    if (x is NamedExpression) {
      final t = litText(x.expression);
      if (t == null) return null;
      named.add('${x.name.label.name}: $t');
    } else {
      final t = litText(x);
      if (t == null) return null;
      inputs.add(t);
    }
  }
  named.sort();
  return <String>[...inputs, ...named];
}

/// Normalised matcher value; null when it cannot be compared by value.
String? matcherText(Expression m) {
  final e = _unwrap(m);
  if (e is SimpleIdentifier) {
    final n = e.name;
    if (n == 'isNull') return 'null';
    if (n == 'isTrue') return 'true';
    if (n == 'isFalse') return 'false';
    if (_throwsNamed.containsKey(n)) return _throwsNamed[n];
    if (_predicateIds.contains(n)) return n;
    return null;
  }
  if (e is MethodInvocation && e.target == null) {
    final n = e.methodName.name;
    if (n == 'equals' && e.argumentList.arguments.length == 1)
      return matcherText(e.argumentList.arguments.first);
    if (n == 'throwsA') {
      final inner = e.argumentList.arguments.isEmpty
          ? null
          : e.argumentList.arguments.first;
      if (inner is MethodInvocation &&
          inner.methodName.name == 'isA' &&
          inner.typeArguments != null) {
        return 'throws:${inner.typeArguments!.arguments.first.toSource()}';
      }
      return 'throws';
    }
    if (_predicateCalls.contains(n)) {
      final parts = <String>[];
      for (final a in e.argumentList.arguments) {
        final t = litText(a is NamedExpression ? a.expression : a);
        if (t == null) return null;
        parts.add(t);
      }
      final tp = e.typeArguments == null
          ? ''
          : '<${e.typeArguments!.arguments.map((t) => t.toSource()).join(', ')}>';
      return '$n$tp(${parts.join(', ')})';
    }
    return null;
  }
  final t = litText(e);
  if (t == null) return null;
  if (t == "''" || t == '[]' || t == '{}') return 'isEmpty';
  return t;
}
