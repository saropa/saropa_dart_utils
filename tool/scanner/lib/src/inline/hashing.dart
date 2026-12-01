/// Canonicalisation and hashing of expanded function text.
///
/// Minimal local hash behind [InlineHasher]; swap for the unified index hash
/// when its public API lands (see WIRING.md).
library;

import 'dart:convert';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:crypto/crypto.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';

import '../hash/hash.dart';
import '../normalize/normalize.dart';
import 'expand.dart';
import 'model.dart';

/// Pluggable hash of a canonical wrapper text.
abstract interface class InlineHasher {
  ({String exact, String struct, int tokens}) hash(String canonicalText);

  /// `exact` is literal-sensitive; `struct` abstracts every literal.
}

/// Default: scanner normaliser + SHA-1 over canonical tokens.
class NormalizerHasher implements InlineHasher {
  const NormalizerHasher();
  @override
  ({String exact, String struct, int tokens}) hash(String canonicalText) {
    final u = normalizeSource(canonicalText);
    // The scanner's exact hash abstracts most literals ('x' and 'y' collide);
    // for inlining evidence use the raw literal text instead.
    final sb = StringBuffer();
    for (final t in u.tokens) {
      final lit =
          t.abstractText == 'STR' ||
          t.abstractText == 'INT' ||
          t.abstractText == 'DBL';
      sb
        ..write(lit ? u.source.substring(t.offset, t.end) : t.text)
        ..write(' ');
    }
    return (
      exact: sha1.convert(utf8.encode(sb.toString())).toString(),
      struct: structHash(u.tokens),
      tokens: u.tokens.length,
    );
  }
}

/// Parameters reordered by first use, `final x = E; return x;` -> `return E;`.
String canonicalForHash(String text) {
  final unit = parseString(content: text, throwIfDiagnostics: false).unit;
  final fd = unit.declarations.whereType<FunctionDeclaration>().firstOrNull;
  if (fd == null) return text;
  final body = fd.functionExpression.body;
  if (body is! BlockFunctionBody) return text;
  final names = <String>[
    for (final p in fd.functionExpression.parameters!.parameters)
      p.name!.lexeme,
  ];
  final first = <String, int>{};
  body.accept(_FirstUse(names.toSet(), first));
  names.sort((a, b) {
    final fa = first[a] ?? 1 << 30;
    final fb = first[b] ?? 1 << 30;
    return fa != fb
        ? fa.compareTo(fb)
        : names.indexOf(a).compareTo(names.indexOf(b));
  });
  var inner = text.substring(
    body.block.leftBracket.end,
    body.block.rightBracket.offset,
  );
  final st = body.block.statements;
  if (st.length >= 2) {
    final last = st.last;
    final prev = st[st.length - 2];
    if (last is ReturnStatement &&
        last.expression is SimpleIdentifier &&
        prev is VariableDeclarationStatement &&
        prev.variables.variables.length == 1 &&
        prev.variables.variables.first.initializer != null &&
        prev.variables.variables.first.name.lexeme ==
            (last.expression as SimpleIdentifier).name) {
      final n = (last.expression as SimpleIdentifier).name;
      var uses = 0;
      body.accept(_CountName(n, () => uses++));
      if (uses == 1) {
        final init = prev.variables.variables.first.initializer!;
        inner =
            '${text.substring(body.block.leftBracket.end, prev.offset)}'
            'return ${text.substring(init.offset, init.end)};';
      }
    }
  }
  return _stripParens('void f(${names.join(', ')}) {\n$inner\n}');
}

/// Removes parentheses that the parse does not need (humans add them freely).
String _stripParens(String text) {
  final unit = parseString(content: text, throwIfDiagnostics: false).unit;
  final drop = <int>[];
  unit.accept(
    _Parens((p) {
      final inner = p.expression;
      final parent = p.parent;
      if (parent == null) return;
      if (!needParen(inner.precedence, parent, p, postfix: isTargetCtx(p))) {
        drop
          ..add(p.leftParenthesis.offset)
          ..add(p.rightParenthesis.offset);
      }
    }),
  );
  if (drop.isEmpty) return text;
  final set = drop.toSet();
  final sb = StringBuffer();
  for (var i = 0; i < text.length; i++) {
    if (!set.contains(i)) sb.write(text[i]);
  }
  return sb.toString();
}

class _Parens extends RecursiveAstVisitor<void> {
  _Parens(this.on);
  final void Function(ParenthesizedExpression) on;
  @override
  void visitParenthesizedExpression(ParenthesizedExpression node) {
    on(node);
    super.visitParenthesizedExpression(node);
  }
}

class _FirstUse extends RecursiveAstVisitor<void> {
  _FirstUse(this.names, this.first);
  final Set<String> names;
  final Map<String, int> first;
  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    if (names.contains(node.name))
      first.putIfAbsent(node.name, () => node.offset);
  }
}

class _CountName extends RecursiveAstVisitor<void> {
  _CountName(this.n, this.on);
  final String n;
  final void Function() on;
  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    if (node.name == n) on();
  }
}

/// Hashes of one function at each distinct expansion level.
List<LevelHash> levelHashes(
  Expander ex,
  FnDef f, {
  InlineHasher hasher = const NormalizerHasher(),
  bool partial = true,
}) {
  final out = <LevelHash>[];
  final seen = <String>{};
  void add(int level, Expansion e, String label) {
    final canon = canonicalForHash(e.text);
    final h = hasher.hash(canon);
    if (!seen.add(h.exact)) return;
    out.add(
      LevelHash(
        level: level,
        exact: h.exact,
        struct: h.struct,
        tokens: h.tokens,
        inlined: <String>[...e.inlined],
        caveats: <String>[...e.caveats],
        text: canon,
      ),
    );
  }

  if (f.unsupported != null) return out;
  add(0, ex.expand(f, 0), '0');
  for (var d = 1; d <= ex.maxDepth; d++) {
    final e = ex.expand(f, d);
    if (e.inlined.isEmpty) break;
    add(d, e, '$d');
  }
  if (partial) {
    final direct = <String>{};
    final full = ex.expand(f, 1);
    for (final id in full.inlined) {
      direct.add(id);
    }
    if (direct.length > 1 && direct.length <= 4) {
      for (final id in direct) {
        final e = ex.expandOnly(f, <String>{id});
        if (e.inlined.isNotEmpty) add(1, e, '1:$id');
      }
    }
  }
  return out;
}
