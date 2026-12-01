/// Single-pass metrics extraction from a `parseString` AST (no resolution).
///
/// Pure and isolate-safe: [analyzeMetrics] takes strings and returns plain
/// records. Definitions are documented in `COGNITIVE.md`-style comments below
/// and in plans/scanner/METRICS_LINTS_INTEGRATION.md.
library;

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/source/line_info.dart';

import '../models.dart';
import 'function_metrics.dart';
import 'metrics_config.dart';

/// Parses [source] and returns the metrics of every function-like and
/// class-like declaration. Never throws on syntax errors (best effort).
///
/// [recordPoints] keeps per-decision-point data for [MetricsIndex] range
/// queries; switch it off for report-only runs to save memory.
FileMetrics analyzeMetrics({
  required String file,
  required String source,
  MetricsConfig config = const MetricsConfig(),
  bool recordPoints = true,
}) {
  final result = parseString(
    content: source,
    path: file,
    throwIfDiagnostics: false,
  );
  final collector = _Collector(
    file: file,
    lineInfo: result.lineInfo,
    config: config,
    recordPoints: recordPoints,
  );
  collector.run(result.unit);
  return FileMetrics(
    file: file,
    functions: collector.functions,
    classes: collector.classes,
    parseErrors: result.errors.length,
  );
}

/// Packs a position as `line << 16 | min(col, 65535)`.
int packPosition(int line, int col) => (line << 16) | (col > 65535 ? 65535 : col);

/// Mutable per-declaration counters.
class _State {
  _State(this.name);

  final String name;
  double cyc = 0;
  int cog = 0;
  int nest = 0; // cognitive nesting level
  int blockDepth = -1;
  int maxBlock = 0;
  int statements = 0;
  int returns = 0;
  int closureDepth = 0;
  final List<int> points = <int>[];
}

class _Collector {
  _Collector({
    required this.file,
    required this.lineInfo,
    required this.config,
    required this.recordPoints,
  }) : _lineStarts = lineInfo.lineStarts;

  final String file;
  final LineInfo lineInfo;
  final MetricsConfig config;
  final bool recordPoints;
  final List<int> _lineStarts;

  final List<FunctionMetrics> functions = <FunctionMetrics>[];
  final List<ClassMetrics> classes = <ClassMetrics>[];

  void run(CompilationUnit unit) {
    for (final d in unit.declarations) {
      if (d is FunctionDeclaration) {
        _function(
          node: d,
          name: d.name,
          qualified: d.name.lexeme,
          kind: d.isGetter
              ? 'getter'
              : d.isSetter
                  ? 'setter'
                  : 'function',
          params: d.functionExpression.parameters,
          body: d.functionExpression.body,
          returnType: d.returnType,
        );
      } else if (d is ClassDeclaration) {
        _class(d, d.name.lexeme, 'class', d.members, d.name);
      } else if (d is MixinDeclaration) {
        _class(d, d.name.lexeme, 'mixin', d.members, d.name);
      } else if (d is EnumDeclaration) {
        _class(d, d.name.lexeme, 'enum', d.members, d.name);
      } else if (d is ExtensionDeclaration) {
        final n = d.name;
        _class(d, n?.lexeme ?? '<extension>', 'extension', d.members,
            n ?? d.extensionKeyword);
      } else if (d is ExtensionTypeDeclaration) {
        _class(d, d.name.lexeme, 'extensionType', d.members, d.name);
      }
    }
  }

  // ---- positions -----------------------------------------------------

  int _lineIndex(int offset) {
    var lo = 0;
    var hi = _lineStarts.length - 1;
    while (lo < hi) {
      final mid = (lo + hi + 1) >> 1;
      if (_lineStarts[mid] <= offset) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return lo;
  }

  Range _range(int start, int end) {
    final a = _lineIndex(start);
    final b = _lineIndex(end);
    return Range(
      startLine: a + 1,
      startCol: start - _lineStarts[a] + 1,
      endLine: b + 1,
      endCol: end - _lineStarts[b] + 1,
    );
  }

  int _pos(int offset) {
    final i = _lineIndex(offset);
    return packPosition(i + 1, offset - _lineStarts[i] + 1);
  }

  Range _nodeRange(AnnotatedNode n) {
    final begin = n.firstTokenAfterCommentAndMetadata;
    return _range(begin.offset, n.end);
  }

  // ---- classes -------------------------------------------------------

  void _class(
    AnnotatedNode node,
    String name,
    String kind,
    List<ClassMember> members,
    Token nameToken,
  ) {
    var fields = 0;
    var methods = 0;
    for (final m in members) {
      if (m is FieldDeclaration) {
        final isStaticConstant =
            m.isStatic && (m.fields.isConst || m.fields.isFinal);
        if (!isStaticConstant) fields += m.fields.variables.length;
      } else if (m is MethodDeclaration) {
        if (!m.isGetter && !m.isSetter) methods++;
      }
    }
    final range = _nodeRange(node);
    classes.add(ClassMetrics(
      file: file,
      name: name,
      kind: kind,
      range: range,
      nameRange: _range(nameToken.offset, nameToken.end),
      fields: fields,
      methods: methods,
      members: members.length,
      lines: range.endLine - range.startLine + 1,
    ));
    for (final m in members) {
      if (m is MethodDeclaration) {
        _function(
          node: m,
          name: m.name,
          qualified: '$name.${m.name.lexeme}',
          className: name,
          kind: m.isGetter
              ? 'getter'
              : m.isSetter
                  ? 'setter'
                  : m.isOperator
                      ? 'operator'
                      : 'method',
          params: m.parameters,
          body: m.body,
          returnType: m.returnType,
        );
      } else if (m is ConstructorDeclaration) {
        final n = m.name;
        _function(
          node: m,
          name: n ?? m.returnType.beginToken,
          qualified: n == null ? name : '$name.${n.lexeme}',
          className: name,
          kind: 'constructor',
          params: m.parameters,
          body: m.body,
          initializers: m.initializers,
        );
      }
    }
  }

  // ---- functions -----------------------------------------------------

  void _function({
    required AnnotatedNode node,
    required Token name,
    required String qualified,
    required String kind,
    required FormalParameterList? params,
    required FunctionBody body,
    String? className,
    TypeAnnotation? returnType,
    NodeList<ConstructorInitializer>? initializers,
  }) {
    if (body is EmptyFunctionBody &&
        (initializers == null || initializers.isEmpty)) {
      return;
    }
    final s = _State(name.lexeme);
    final w = _Walker(this, s);
    if (initializers != null) {
      for (final i in initializers) {
        i.accept(w);
      }
    }
    body.accept(w);
    // Body tokens: LOC. Whole declaration: Halstead.
    final begin = node.firstTokenAfterCommentAndMetadata;
    final scan = _scanTokens(begin, node.endToken, body.offset);

    var total = 0;
    var required = 0;
    if (params != null) {
      for (final p in params.parameters) {
        total++;
        if (p.isRequiredPositional || p.isRequiredNamed) required++;
      }
    }
    final lexeme = name.lexeme;
    var isBuild = false;
    if (kind == 'method' || kind == 'function') {
      if (lexeme == 'build' && total == 1) {
        isBuild = true;
      } else if (lexeme.startsWith('build') || lexeme.startsWith('_build')) {
        final rt = returnType?.toSource() ?? '';
        isBuild = rt.endsWith('Widget') || rt.endsWith('Widget?');
      }
    }
    functions.add(FunctionMetrics(
      file: file,
      name: qualified,
      kind: kind,
      className: className,
      range: _nodeRange(node),
      nameRange: _range(name.offset, name.end),
      cyclomatic: s.cyc.truncate() + 1,
      cognitive: s.cog,
      maxNesting: s.maxBlock,
      loc: scan.loc,
      statements: s.statements,
      params: total,
      requiredParams: required,
      returns: s.returns,
      isBuild: isBuild,
      halstead: scan.halstead,
      points: recordPoints ? s.points : const <int>[],
    ));
  }

  // ---- token pass: LOC and Halstead-lite -----------------------------

  _TokenScan _scanTokens(Token begin, Token end, int bodyOffset) {
    var loc = 0;
    var lastLine = -1; // last counted line index
    var li = _lineIndex(bodyOffset);
    final doH = config.halstead;
    final ops = <String>{};
    final opnds = <String>{};
    var nOps = 0;
    var nOpnds = 0;
    Token t = begin;
    while (true) {
      final type = t.type;
      if (type == TokenType.EOF) break;
      final off = t.offset;
      if (off >= bodyOffset) {
        while (li + 1 < _lineStarts.length && _lineStarts[li + 1] <= off) {
          li++;
        }
        var endLine = li;
        if (type == TokenType.STRING && t.length > 1) {
          // Multi-line strings span lines.
          final e = t.end - 1;
          var k = li;
          while (k + 1 < _lineStarts.length && _lineStarts[k + 1] <= e) {
            k++;
          }
          endLine = k;
        }
        if (li > lastLine) {
          loc += endLine - li + 1;
          lastLine = endLine;
        } else if (endLine > lastLine) {
          loc += endLine - lastLine;
          lastLine = endLine;
        }
      }
      if (doH) {
        if (type == TokenType.IDENTIFIER ||
            type == TokenType.INT ||
            type == TokenType.DOUBLE ||
            type == TokenType.HEXADECIMAL ||
            type == TokenType.STRING) {
          nOpnds++;
          opnds.add(t.lexeme);
        } else if (t.type.isKeyword &&
            (t.lexeme == 'true' || t.lexeme == 'false' || t.lexeme == 'null')) {
          nOpnds++;
          opnds.add(t.lexeme);
        } else {
          final lx = type.lexeme;
          if (lx != ')' && lx != ']' && lx != '}' && lx != ';' && lx != ',') {
            nOps++;
            ops.add(t.lexeme);
          }
        }
      }
      if (identical(t, end) || t.next == null || identical(t.next, t)) break;
      t = t.next!;
    }
    return _TokenScan(
      loc,
      doH
          ? Halstead(
              distinctOperators: ops.length,
              distinctOperands: opnds.length,
              totalOperators: nOps,
              totalOperands: nOpnds,
            )
          : null,
    );
  }
}

class _TokenScan {
  _TokenScan(this.loc, this.halstead);
  final int loc;
  final Halstead? halstead;
}

/// Finds branching inside a switch case body (flat dispatch table test).
class _Branchy extends RecursiveAstVisitor<void> {
  bool found = false;
  @override
  void visitIfStatement(IfStatement node) => found = true;
  @override
  void visitForStatement(ForStatement node) => found = true;
  @override
  void visitWhileStatement(WhileStatement node) => found = true;
  @override
  void visitDoStatement(DoStatement node) => found = true;
  @override
  void visitSwitchStatement(SwitchStatement node) => found = true;
  @override
  void visitCatchClause(CatchClause node) => found = true;
  @override
  void visitConditionalExpression(ConditionalExpression node) => found = true;
  @override
  void visitBinaryExpression(BinaryExpression node) {
    final op = node.operator.lexeme;
    if (op == '&&' || op == '||' || op == '??') {
      found = true;
      return;
    }
    super.visitBinaryExpression(node);
  }
}

/// The one AST walk per declaration.
///
/// Cognitive complexity (Sonar-style) with Dart handling:
/// - `if`, `for`/`for-in`, `while`, `do`, `switch` (statement or expression),
///   `catch`, `?:`: +1 plus the current nesting level; their contents nest +1.
/// - `else if`: +1 (no nesting); plain `else`: +1 (no nesting).
/// - `&&`, `||`, `??`: +1 per sequence of the same operator (not per operand).
///   `?.`, `!`, `??=`, cascades (`..`), `await`/`async`/`yield`: +0.
/// - collection `if`/`for` (elements): same as the statement forms.
/// - lambdas / local functions: no increment, but their body nests +1 and
///   their branches are included in the enclosing function.
/// - `case`/arms of a switch, `try`, `finally`: +0 (the switch itself counts).
/// - labeled `break`/`continue`: +1. Direct recursion (unqualified call to
///   the function's own name): +1. Pattern `||`/`&&`: +1 each.
///
/// Cyclomatic follows saropa_lints exactly (see [MetricsConfig]); closures are
/// not descended for cyclomatic and returns.
class _Walker extends GeneralizingAstVisitor<void> {
  _Walker(this.c, this.s);

  final _Collector c;
  final _State s;

  void _count(AstNode n) {
    s.statements++;
  }

  void _pt(AstNode n, double cyc, int cog) {
    if (!c.recordPoints || (cyc == 0 && cog == 0)) return;
    s.points
      ..add(c._pos(n.offset))
      ..add((cyc * 100).round())
      ..add(cog);
  }

  void _cyc(AstNode n, [double w = 1]) {
    if (s.closureDepth == 0) s.cyc += w;
    _pt(n, s.closureDepth == 0 ? w : 0, 0);
  }

  /// Structural increment: +1 plus nesting. Returns after recording.
  void _structural(AstNode n, {double cyc = 1}) {
    final inc = 1 + s.nest;
    s.cog += inc;
    if (s.closureDepth == 0) s.cyc += cyc;
    _pt(n, s.closureDepth == 0 ? cyc : 0, inc);
  }

  void _flat(AstNode n, {double cyc = 0}) {
    s.cog += 1;
    if (cyc != 0 && s.closureDepth == 0) s.cyc += cyc;
    _pt(n, s.closureDepth == 0 ? cyc : 0, 1);
  }

  void _nested(AstNode n) {
    s.nest++;
    n.accept(this);
    s.nest--;
  }

  @override
  void visitStatement(Statement node) {
    if (node is! Block && node is! EmptyStatement) _count(node);
    super.visitStatement(node);
  }

  @override
  void visitBlock(Block node) {
    s.blockDepth++;
    if (s.blockDepth > s.maxBlock) s.maxBlock = s.blockDepth;
    node.visitChildren(this);
    s.blockDepth--;
  }

  @override
  void visitIfStatement(IfStatement node) => _if(node, false);

  void _if(IfStatement node, bool isElseIf) {
    _count(node);
    if (isElseIf) {
      _flat(node, cyc: 1);
    } else {
      _structural(node);
    }
    node.expression.accept(this);
    node.caseClause?.accept(this);
    _nested(node.thenStatement);
    final e = node.elseStatement;
    if (e is IfStatement) {
      _if(e, true);
    } else if (e != null) {
      _flat(e);
      _nested(e);
    }
  }

  @override
  void visitForStatement(ForStatement node) {
    _count(node);
    _structural(node);
    s.nest++;
    node.visitChildren(this);
    s.nest--;
  }

  @override
  void visitWhileStatement(WhileStatement node) {
    _count(node);
    _structural(node);
    s.nest++;
    node.visitChildren(this);
    s.nest--;
  }

  @override
  void visitDoStatement(DoStatement node) {
    _count(node);
    _structural(node);
    s.nest++;
    node.visitChildren(this);
    s.nest--;
  }

  @override
  void visitSwitchStatement(SwitchStatement node) {
    _count(node);
    final flat = _isFlatDispatch(node);
    final cyc = flat
        ? 1.0 + node.members.length * c.config.flatSwitchWeight
        : 0.0;
    _structural(node, cyc: cyc);
    node.expression.accept(this);
    s.nest++;
    for (final m in node.members) {
      if (!flat && m is! SwitchDefault) _cyc(m);
      m.accept(this);
    }
    s.nest--;
  }

  @override
  void visitSwitchExpression(SwitchExpression node) {
    _structural(node, cyc: 0);
    node.expression.accept(this);
    s.nest++;
    for (final cs in node.cases) {
      if (c.config.cyclomaticExtended) _cyc(cs);
      cs.accept(this);
    }
    s.nest--;
  }

  @override
  void visitCatchClause(CatchClause node) {
    _structural(node);
    s.nest++;
    node.visitChildren(this);
    s.nest--;
  }

  @override
  void visitConditionalExpression(ConditionalExpression node) {
    _structural(node);
    node.condition.accept(this);
    _nested(node.thenExpression);
    _nested(node.elseExpression);
  }

  @override
  void visitIfElement(IfElement node) => _ifElement(node, false);

  void _ifElement(IfElement node, bool isElseIf) {
    final ext = c.config.cyclomaticExtended ? 1.0 : 0.0;
    if (isElseIf) {
      _flat(node, cyc: ext);
    } else {
      _structural(node, cyc: ext);
    }
    node.expression.accept(this);
    node.caseClause?.accept(this);
    _nested(node.thenElement);
    final e = node.elseElement;
    if (e is IfElement) {
      _ifElement(e, true);
    } else if (e != null) {
      _flat(e);
      _nested(e);
    }
  }

  @override
  void visitForElement(ForElement node) {
    _structural(node, cyc: c.config.cyclomaticExtended ? 1.0 : 0.0);
    s.nest++;
    node.visitChildren(this);
    s.nest--;
  }

  @override
  void visitBinaryExpression(BinaryExpression node) {
    final op = node.operator.lexeme;
    if (op == '&&' || op == '||' || op == '??') {
      if (s.closureDepth == 0) s.cyc += 1;
      final p = node.parent;
      final continues = p is BinaryExpression &&
          p.operator.lexeme == op &&
          identical(p.leftOperand, node);
      if (!continues) s.cog += 1;
      _pt(node, s.closureDepth == 0 ? 1 : 0, continues ? 0 : 1);
    }
    node.visitChildren(this);
  }

  @override
  void visitLogicalOrPattern(LogicalOrPattern node) {
    _flat(node);
    node.visitChildren(this);
  }

  @override
  void visitLogicalAndPattern(LogicalAndPattern node) {
    _flat(node);
    node.visitChildren(this);
  }

  @override
  void visitBreakStatement(BreakStatement node) {
    _count(node);
    if (node.label != null) _flat(node);
  }

  @override
  void visitContinueStatement(ContinueStatement node) {
    _count(node);
    if (node.label != null) _flat(node);
  }

  @override
  void visitReturnStatement(ReturnStatement node) {
    _count(node);
    if (s.closureDepth == 0) s.returns++;
    node.visitChildren(this);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (node.target == null && node.methodName.name == s.name) {
      _flat(node);
    }
    node.visitChildren(this);
  }

  @override
  void visitFunctionExpression(FunctionExpression node) {
    // A closure or local function: no increment, deeper nesting, and its own
    // Block depth (saropa_lints resets at function bodies).
    final savedDepth = s.blockDepth;
    s.blockDepth = -1;
    s.closureDepth++;
    s.nest++;
    node.visitChildren(this);
    s.nest--;
    s.closureDepth--;
    s.blockDepth = savedDepth;
  }

  bool _isFlatDispatch(SwitchStatement node) {
    if (node.members.length < 2) return false;
    for (final m in node.members) {
      final NodeList<Statement> stmts;
      if (m is SwitchPatternCase) {
        if (m.guardedPattern.whenClause != null) return false;
        stmts = m.statements;
      } else if (m is SwitchDefault) {
        stmts = m.statements;
      } else {
        return false;
      }
      if (stmts.length != 1) return false;
      final st = stmts.first;
      if (st is BreakStatement || st is ContinueStatement) continue;
      final b = _Branchy();
      st.accept(b);
      if (b.found) return false;
    }
    return true;
  }
}
