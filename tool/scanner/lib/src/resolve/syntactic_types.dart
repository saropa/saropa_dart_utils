/// Cheap syntactic type proofs for the SDK-less fallback of the `needsResolve`
/// type check (no analyzer context, no Dart SDK, no `pub get`).
///
/// Evidence used, in order: literals (`''`, `[]`, `{k: v}`, `1`), well-known
/// calls (`.toString()`, `.toList()`, `.split()`, `DateTime.now()`, `List.of`),
/// `as T` casts, and the explicitly declared (or literal-initialised) type of a
/// local variable, parameter, field or top-level variable found by walking the
/// enclosing scopes of the receiver. Anything else yields null (unknown), never
/// a guess. A verdict of `false` is only given when the inferred type is a core
/// type that is provably not a subtype of the expected one.
library;

import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/analysis/utilities.dart' show parseString;

/// Core supertypes (transitively) of the core types this layer can name.
const Map<String, Set<String>> _supers = <String, Set<String>>{
  'String': <String>{'Pattern', 'Comparable'},
  'List': <String>{'Iterable'},
  'Set': <String>{'Iterable'},
  'Map': <String>{},
  'Iterable': <String>{},
  'int': <String>{'num', 'Comparable'},
  'double': <String>{'num', 'Comparable'},
  'num': <String>{'Comparable'},
  'bool': <String>{},
  'DateTime': <String>{'Comparable'},
  'Duration': <String>{'Comparable'},
  'Uri': <String>{},
  'RegExp': <String>{'Pattern'},
  'StringBuffer': <String>{},
};

/// Verdicts against parsed files (parse results are cached per source text).
class SyntacticTypes {
  final Map<String, CompilationUnit?> _units = <String, CompilationUnit?>{};

  CompilationUnit? _parse(String key, String source) =>
      _units.putIfAbsent(key, () {
        try {
          return parseString(content: source, throwIfDiagnostics: false).unit;
        } on Object {
          return null;
        }
      });

  /// True/false when the receiver expression at `[offset, offset+length)` of
  /// [source] provably has / lacks [expectedType]; null when unknown.
  bool? receiverMatches(
    String key,
    String source,
    int offset,
    int length,
    String expectedType,
  ) {
    final expected = _base(expectedType);
    if (expected == null) return null;
    if (expected == 'Object' || expected == 'dynamic') return true;
    final unit = _parse(key, source);
    if (unit == null) return null;
    final finder = _Exact(offset, offset + length);
    unit.accept(finder);
    final node = finder.found;
    if (node == null) return null;
    final t = inferType(node, 0);
    if (t == null) return null;
    if (t == expected || (_supers[t]?.contains(expected) ?? false)) return true;
    // Provably not a subtype only when both are core types we know the hierarchy of.
    return _supers.containsKey(t) && _supers.containsKey(expected)
        ? false
        : null;
  }

  /// Core type name of [e] or null.
  String? inferType(Expression e, int depth) {
    if (depth > 6) return null;
    if (e is ParenthesizedExpression) return inferType(e.expression, depth + 1);
    if (e is PostfixExpression && e.operator.lexeme == '!')
      return inferType(e.operand, depth + 1);
    if (e is AsExpression) return _typeName(e.type);
    if (e is StringLiteral) return 'String';
    if (e is IntegerLiteral) return 'int';
    if (e is DoubleLiteral) return 'double';
    if (e is BooleanLiteral) return 'bool';
    if (e is ListLiteral) return 'List';
    if (e is SetOrMapLiteral) {
      final n = e.typeArguments?.arguments.length;
      if (n == 2) return 'Map';
      if (n == 1) return 'Set';
      if (e.elements.isNotEmpty) {
        final first = e.elements.first;
        if (first is MapLiteralEntry) return 'Map';
        if (first is Expression) return 'Set';
      }
      return null;
    }
    if (e is InstanceCreationExpression)
      return _core(e.constructorName.type.name2.lexeme);
    if (e is MethodInvocation) {
      final target = e.realTarget;
      final name = e.methodName.name;
      if (target == null) return null;
      if (target is SimpleIdentifier &&
          target.name == 'DateTime' &&
          (name == 'now' ||
              name == 'parse' ||
              name == 'utc' ||
              name == 'fromMillisecondsSinceEpoch')) {
        return 'DateTime';
      }
      if (target is SimpleIdentifier &&
          (target.name == 'List' ||
              target.name == 'Set' ||
              target.name == 'Map') &&
          const <String>{
            'of',
            'from',
            'filled',
            'generate',
            'empty',
            'unmodifiable',
          }.contains(name)) {
        return target.name;
      }
      switch (name) {
        case 'toString':
        case 'trim':
        case 'trimLeft':
        case 'trimRight':
        case 'toLowerCase':
        case 'toUpperCase':
        case 'substring':
        case 'replaceAll':
        case 'replaceFirst':
        case 'padLeft':
        case 'padRight':
        case 'join':
          final recv = inferType(target, depth + 1);
          if (name == 'toString' || name == 'join' || recv == 'String')
            return 'String';
          return null;
        case 'toList':
        case 'split':
          if (name == 'split')
            return inferType(target, depth + 1) == 'String' ? 'List' : null;
          return 'List';
        case 'toSet':
          return 'Set';
      }
      return null;
    }
    if (e is PrefixedIdentifier || e is PropertyAccess) {
      final member = e is PrefixedIdentifier
          ? e.identifier.name
          : (e as PropertyAccess).propertyName.name;
      if (member == 'length' || member == 'hashCode') return 'int';
      return null;
    }
    if (e is SimpleIdentifier) return _declaredType(e, depth);
    if (e is ConditionalExpression) {
      final a = inferType(e.thenExpression, depth + 1);
      return a != null && a == inferType(e.elseExpression, depth + 1)
          ? a
          : null;
    }
    return null;
  }

  String? _declaredType(SimpleIdentifier id, int depth) {
    final name = id.name;
    for (AstNode? n = id.parent; n != null; n = n.parent) {
      // Block-local declarations that appear before the use.
      if (n is Block) {
        for (final s in n.statements) {
          if (s.offset >= id.offset) break;
          if (s is VariableDeclarationStatement) {
            final t = _fromList(s.variables, name, depth);
            if (t != null) return t.$1;
          }
        }
      }
      if (n is ForStatement) {
        final parts = n.forLoopParts;
        if (parts is ForPartsWithDeclarations) {
          final t = _fromList(parts.variables, name, depth);
          if (t != null) return t.$1;
        } else if (parts is ForEachPartsWithDeclaration &&
            parts.loopVariable.name.lexeme == name) {
          final ty = parts.loopVariable.type;
          return ty == null ? null : _typeName(ty);
        }
      }
      FormalParameterList? params;
      if (n is FunctionExpression) params = n.parameters;
      if (n is MethodDeclaration) params = n.parameters;
      if (n is FunctionDeclaration) params = n.functionExpression.parameters;
      if (n is ConstructorDeclaration) params = n.parameters;
      if (params != null) {
        for (final p in params.parameters) {
          final core = p is DefaultFormalParameter ? p.parameter : p;
          if (core.name?.lexeme != name) continue;
          if (core is SimpleFormalParameter)
            return core.type == null ? null : _typeName(core.type!);
          if (core is FieldFormalParameter)
            return core.type == null ? null : _typeName(core.type!);
          return null;
        }
      }
      if (n is ClassDeclaration ||
          n is MixinDeclaration ||
          n is ExtensionDeclaration ||
          n is EnumDeclaration) {
        final members = n is ClassDeclaration
            ? n.members
            : n is MixinDeclaration
                ? n.members
                : n is ExtensionDeclaration
                    ? n.members
                    : (n as EnumDeclaration).members;
        for (final m in members) {
          if (m is FieldDeclaration) {
            final t = _fromList(m.fields, name, depth);
            if (t != null) return t.$1;
          }
        }
      }
      if (n is CompilationUnit) {
        for (final d in n.declarations) {
          if (d is TopLevelVariableDeclaration) {
            final t = _fromList(d.variables, name, depth);
            if (t != null) return t.$1;
          }
        }
      }
    }
    return null;
  }

  /// `(type,)` when [list] declares [name]; null when it does not.
  (String?,)? _fromList(VariableDeclarationList list, String name, int depth) {
    for (final v in list.variables) {
      if (v.name.lexeme != name) continue;
      if (list.type != null) return (_typeName(list.type!),);
      final init = v.initializer;
      return (init == null ? null : inferType(init, depth + 1),);
    }
    return null;
  }

  static String? _typeName(TypeAnnotation t) =>
      t is NamedType ? _core(t.name2.lexeme) : null;

  /// The name when it is a core type this layer knows, else null.
  static String? _core(String n) => _supers.containsKey(n) ? n : null;

  static String? _base(String t) {
    final m =
        RegExp(r'^\s*([A-Za-z_$][\w$]*(?:\.[A-Za-z_$][\w$]*)?)').firstMatch(t);
    if (m == null) return null;
    final n = m.group(1)!;
    return n.contains('.') ? n.split('.').last : n;
  }
}

class _Exact extends GeneralizingAstVisitor<void> {
  _Exact(this.start, this.end);
  final int start;
  final int end;
  Expression? found;

  @override
  void visitNode(AstNode node) {
    if (found == null && node.end >= start && node.offset <= end)
      super.visitNode(node);
    if (found == null &&
        node is Expression &&
        node.offset == start &&
        node.end == end) found = node;
  }
}
