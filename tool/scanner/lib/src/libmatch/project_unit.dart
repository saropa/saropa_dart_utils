/// One project source file prepared for clone matching against the util index.
library;

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';

import '../normalize/normalize.dart';
import 'tokens.dart';
import 'util_model.dart';

enum WinKind { expr, run }

/// A syntactic window (expression node or contiguous statement run) over the
/// canonical token stream: tokens `[s, e)`.
class Win {
  const Win(this.s, this.e, this.kind, this.memberIdx, this.so, this.eo);
  final int s;
  final int e;

  /// Source offsets of the AST node(s) covered (token ranges drop types /
  /// `final`, so replacement ranges use these).
  final int so;
  final int eo;
  final WinKind kind;

  /// Index into [ProjectUnit.members] (-1 outside any function).
  final int memberIdx;
}

/// Enclosing function-like member of the project file.
class MemberInfo {
  MemberInfo(
    this.name,
    this.s,
    this.e,
    this.isAsync,
    this.isStaticOrTop, {
    this.inExtension = false,
  });
  final String name;

  /// True for a member declared inside an `extension` (a project-defined util, not call-site code).
  final bool inExtension;
  final int s;
  final int e;
  final bool isAsync;
  final bool isStaticOrTop;

  /// Explicit declared types by variable / parameter name.
  final Map<String, String> declTypes = <String, String>{};
}

class ProjectUnit {
  ProjectUnit._(this.rel, this.norm);

  final String rel;
  final NormalizedUnit norm;
  late final List<String> text;
  late final List<String?> lit;
  late final List<String> l3;
  final Map<int, (int, int)> exprSpans = <int, (int, int)>{};
  final Set<int> declTokens = <int>{};
  final List<Win> exprWins = <Win>[];
  final List<Win> runWins = <Win>[];
  final List<MemberInfo> members = <MemberInfo>[];

  static int key(int s, int e) => s * 16777216 + e;

  bool isExprSpan(int s, int e) => exprSpans.containsKey(key(s, e));

  /// Source text of the expression node spanning tokens `[s, e)`.
  String exprText(int s, int e) {
    final o = exprSpans[key(s, e)];
    return o == null
        ? source.substring(tokens[s].offset, tokens[e - 1].end)
        : source.substring(o.$1, o.$2);
  }

  List<CanonToken> get tokens => norm.tokens;
  String get source => norm.source;

  /// Builds the unit; null when the file does not parse or is trivially small.
  static ProjectUnit? build(
    String rel,
    String source, {
    int maxRunStatements = 10,
    int maxWindowTokens = 900,
  }) {
    final norm = normalizeSource(source);
    if (norm.hasErrors || norm.tokens.length < 8) return null;
    final u = ProjectUnit._(rel, norm);
    final toks = norm.tokens;
    u.text = List<String>.generate(
      toks.length,
      (i) => toks[i].text,
      growable: false,
    );
    u.lit = List<String?>.generate(
      toks.length,
      (i) => isLiteralText(toks[i].text)
          ? litValue(source.substring(toks[i].offset, toks[i].end))
          : null,
      growable: false,
    );
    u.l3 = List<String>.generate(
      toks.length,
      (i) => l3Of(u.text[i]),
      growable: false,
    );

    final offsets = List<int>.generate(
      toks.length,
      (i) => toks[i].offset,
      growable: false,
    );
    int lower(int off) {
      var lo = 0;
      var hi = offsets.length;
      while (lo < hi) {
        final mid = (lo + hi) >> 1;
        if (offsets[mid] < off) {
          lo = mid + 1;
        } else {
          hi = mid;
        }
      }
      return lo;
    }

    final parsed = parseString(content: source, throwIfDiagnostics: false);
    final v = _Collector(u, lower, maxRunStatements, maxWindowTokens);
    parsed.unit.accept(v);
    u.exprWins.sort(
      (a, b) => a.s != b.s ? a.s.compareTo(b.s) : a.e.compareTo(b.e),
    );
    u.runWins.sort(
      (a, b) => a.s != b.s ? a.s.compareTo(b.s) : a.e.compareTo(b.e),
    );
    return u;
  }

  /// First index in [wins] whose start is >= [s].
  static int firstAtOrAfter(List<Win> wins, int s) {
    var lo = 0;
    var hi = wins.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (wins[mid].s < s) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  /// True when token `i` declares a variable lying inside `[s, e)`.
  bool isDeclIn(int i, int s, int e) =>
      i >= s && i < e && declTokens.contains(i);

  /// Texts of variables declared inside `[s, e)`.
  Set<String> declaredTexts(int s, int e) => <String>{
        for (var i = s; i < e; i++)
          if (declTokens.contains(i)) text[i],
      };
}

class _Collector extends UnifyingAstVisitor<void> {
  _Collector(this.u, this.lower, this.maxRun, this.maxTokens);

  final ProjectUnit u;
  final int Function(int) lower;
  final int maxRun;
  final int maxTokens;
  int _member = -1;

  void _decl(int offset, String? type, String name) {
    final i = lower(offset);
    if (i < u.tokens.length && u.tokens[i].offset == offset)
      u.declTokens.add(i);
    if (type != null && _member >= 0) u.members[_member].declTypes[name] = type;
  }

  @override
  void visitNode(AstNode node) {
    final prevMember = _member;
    if (node is FunctionDeclaration && node.parent is CompilationUnit ||
        node is MethodDeclaration ||
        node is ConstructorDeclaration) {
      final s = lower(node.offset);
      final e = lower(node.end);
      String name = '';
      var isAsync = false;
      var top = false;
      if (node is FunctionDeclaration) {
        name = node.name.lexeme;
        isAsync = node.functionExpression.body.isAsynchronous;
        top = true;
      } else if (node is MethodDeclaration) {
        name = node.name.lexeme;
        isAsync = node.body.isAsynchronous;
        top = node.isStatic;
      } else if (node is ConstructorDeclaration) {
        name = node.name?.lexeme ?? '';
        isAsync = false;
      }
      u.members.add(
        MemberInfo(
          name,
          s,
          e,
          isAsync,
          top,
          inExtension:
              node is MethodDeclaration && node.parent is ExtensionDeclaration,
        ),
      );
      _member = u.members.length - 1;
    }
    if (node is Expression) _expr(node);
    if (node is Block) _block(node);
    if (node is VariableDeclaration) {
      final list = node.parent;
      final type =
          list is VariableDeclarationList ? list.type?.toSource() : null;
      _decl(node.name.offset, type, node.name.lexeme);
    } else if (node is SimpleFormalParameter) {
      final n = node.name;
      if (n != null) _decl(n.offset, node.type?.toSource(), n.lexeme);
    } else if (node is DeclaredIdentifier) {
      _decl(node.name.offset, node.type?.toSource(), node.name.lexeme);
    } else if (node is CatchClause) {
      final a = node.exceptionParameter;
      final b = node.stackTraceParameter;
      if (a != null) _decl(a.name.offset, null, a.name.lexeme);
      if (b != null) _decl(b.name.offset, null, b.name.lexeme);
    } else if (node is DeclaredVariablePattern) {
      _decl(node.name.offset, null, node.name.lexeme);
    } else if (node is FunctionDeclarationStatement) {
      _decl(
        node.functionDeclaration.name.offset,
        null,
        node.functionDeclaration.name.lexeme,
      );
    }
    node.visitChildren(this);
    _member = prevMember;
  }

  void _expr(Expression n) {
    if (n is NamedExpression) return;
    final par = n.parent;
    if (n is SimpleIdentifier) {
      if (par is PrefixedIdentifier && par.identifier == n) return;
      if (par is PropertyAccess && par.propertyName == n) return;
      if (par is MethodInvocation && par.methodName == n) {
        // `f(x)` with a plain lower-case callee is a tear-off-able value;
        // `Type(x)` (constructor) and `a.f(x)` are not standalone expressions.
        if (par.target != null || par.isCascaded) return;
        final c0 = n.name.replaceFirst(RegExp(r'^_+'), '');
        if (c0.isEmpty || c0.codeUnitAt(0) < 0x61 || c0.codeUnitAt(0) > 0x7a)
          return;
      }
      if (par is Label || par is ConstructorName || par is Annotation) return;
    }
    final s = lower(n.offset);
    final e = lower(n.end);
    if (e <= s) return;
    u.exprSpans.putIfAbsent(ProjectUnit.key(s, e), () => (n.offset, n.end));
    if (e - s >= 4 && e - s <= u.tokens.length && e - s <= maxTokens) {
      u.exprWins.add(Win(s, e, WinKind.expr, _member, n.offset, n.end));
    }
  }

  void _block(Block b) {
    final st = b.statements;
    final n = st.length;
    void add(int i, int j) {
      final s = lower(st[i].offset);
      final e = lower(st[j].end);
      if (e <= s || e - s > maxTokens) return;
      if (_seen.add(ProjectUnit.key(s, e))) {
        u.runWins.add(Win(s, e, WinKind.run, _member, st[i].offset, st[j].end));
      }
    }

    for (var i = 0; i < n; i++) {
      for (var j = i; j < n && j < i + maxRun; j++) {
        add(i, j);
      }
      add(i, n - 1); // suffix run (util body is the tail of the function)
    }
    for (var j = 0; j < n; j++) {
      add(0, j); // prefix run
    }
  }

  final Set<int> _seen = <int>{};
}
