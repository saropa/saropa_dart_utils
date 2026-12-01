/// Single-pass cyclomatic + code-line extraction from a `parseString` AST.
///
/// Pure and isolate-safe. Cyclomatic follows saropa_lints
/// `avoid_high_cyclomatic_complexity`: closures are not descended, a flat
/// dispatch switch weighs 0.2 per case, `??` counts, `?.`/cascades/await do
/// not. Only used to weight clone clusters; no findings are produced here.
library;

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/source/line_info.dart';

import '../models.dart';
import 'function_metrics.dart';

/// Weight of one case of a flat switch dispatch table (saropa_lints: 0.2).
const double _kFlatSwitchWeight = 0.2;

/// Parses [source] and returns cyclomatic + LOC of every function-like
/// declaration. Never throws on syntax errors (best effort).
///
/// [recordPoints] keeps per-decision-point data for [MetricsIndex] range
/// queries; switch it off to save memory when only whole functions are priced.
FileMetrics analyzeMetrics({
  required String file,
  required String source,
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
    recordPoints: recordPoints,
  )..run(result.unit);
  return FileMetrics(
    file: file,
    functions: collector.functions,
    parseErrors: result.errors.length,
  );
}

/// Packs a position as `line << 16 | min(col, 65535)`.
int packPosition(int line, int col) =>
    (line << 16) | (col > 65535 ? 65535 : col);

class _Collector {
  _Collector({
    required this.file,
    required this.lineInfo,
    required this.recordPoints,
  }) : _lineStarts = lineInfo.lineStarts;

  final String file;
  final LineInfo lineInfo;
  final bool recordPoints;
  final List<int> _lineStarts;
  final List<FunctionMetrics> functions = <FunctionMetrics>[];

  void run(CompilationUnit unit) {
    for (final d in unit.declarations) {
      if (d is FunctionDeclaration) {
        _function(d, d.name.lexeme, d.functionExpression.body);
      } else if (d is ClassDeclaration) {
        _members(d.name.lexeme, d.members);
      } else if (d is MixinDeclaration) {
        _members(d.name.lexeme, d.members);
      } else if (d is EnumDeclaration) {
        _members(d.name.lexeme, d.members);
      } else if (d is ExtensionDeclaration) {
        _members(d.name?.lexeme ?? '<extension>', d.members);
        // ignore: experimental_member_use
      } else if (d is ExtensionTypeDeclaration) {
        _members(d.name.lexeme, d.members);
      }
    }
  }

  void _members(String cls, List<ClassMember> members) {
    for (final m in members) {
      if (m is MethodDeclaration) {
        _function(m, '$cls.${m.name.lexeme}', m.body);
      } else if (m is ConstructorDeclaration) {
        final n = m.name;
        _function(
          m,
          n == null ? cls : '$cls.${n.lexeme}',
          m.body,
          initializers: m.initializers,
        );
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

  int pos(int offset) {
    final i = _lineIndex(offset);
    return packPosition(i + 1, offset - _lineStarts[i] + 1);
  }

  // ---- functions -----------------------------------------------------

  void _function(
    AnnotatedNode node,
    String qualified,
    FunctionBody body, {
    NodeList<ConstructorInitializer>? initializers,
  }) {
    if (body is EmptyFunctionBody &&
        (initializers == null || initializers.isEmpty)) {
      return;
    }
    final w = _CyclomaticWalker(this);
    initializers?.forEach((i) => i.accept(w));
    body.accept(w);
    final begin = node.firstTokenAfterCommentAndMetadata;
    functions.add(
      FunctionMetrics(
        file: file,
        name: qualified,
        range: _range(begin.offset, node.end),
        cyclomatic: w.cyc.truncate() + 1,
        loc: _codeLines(begin, node.endToken, body.offset),
        points: recordPoints ? w.points : const <int>[],
      ),
    );
  }

  /// Lines holding at least one token of the body (comments are not tokens).
  int _codeLines(Token begin, Token end, int bodyOffset) {
    var loc = 0;
    var lastLine = -1;
    var li = _lineIndex(bodyOffset);
    Token t = begin;
    while (t.type != TokenType.EOF) {
      final off = t.offset;
      if (off >= bodyOffset) {
        while (li + 1 < _lineStarts.length && _lineStarts[li + 1] <= off) {
          li++;
        }
        var endLine = li;
        if (t.type == TokenType.STRING && t.length > 1) {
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
      if (identical(t, end) || t.next == null || identical(t.next, t)) break;
      t = t.next!;
    }
    return loc;
  }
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

class _CyclomaticWalker extends RecursiveAstVisitor<void> {
  _CyclomaticWalker(this.c);

  final _Collector c;
  double cyc = 0;
  final List<int> points = <int>[];

  void _add(AstNode n, [double w = 1]) {
    cyc += w;
    if (c.recordPoints) {
      points
        ..add(c.pos(n.offset))
        ..add((w * 100).round());
    }
  }

  @override
  void visitIfStatement(IfStatement node) {
    _add(node);
    super.visitIfStatement(node);
  }

  @override
  void visitForStatement(ForStatement node) {
    _add(node);
    super.visitForStatement(node);
  }

  @override
  void visitWhileStatement(WhileStatement node) {
    _add(node);
    super.visitWhileStatement(node);
  }

  @override
  void visitDoStatement(DoStatement node) {
    _add(node);
    super.visitDoStatement(node);
  }

  @override
  void visitCatchClause(CatchClause node) {
    _add(node);
    super.visitCatchClause(node);
  }

  @override
  void visitConditionalExpression(ConditionalExpression node) {
    _add(node);
    super.visitConditionalExpression(node);
  }

  @override
  void visitBinaryExpression(BinaryExpression node) {
    final op = node.operator.lexeme;
    if (op == '&&' || op == '||' || op == '??') _add(node);
    super.visitBinaryExpression(node);
  }

  @override
  void visitSwitchStatement(SwitchStatement node) {
    final flat = _isFlatDispatch(node);
    if (flat) {
      _add(node, 1.0 + node.members.length * _kFlatSwitchWeight);
    } else {
      for (final m in node.members) {
        if (m is! SwitchDefault) _add(m);
      }
    }
    super.visitSwitchStatement(node);
  }

  /// Closures and local functions are not descended (saropa_lints).
  @override
  void visitFunctionExpression(FunctionExpression node) {}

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
