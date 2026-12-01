/// Literal normalisation shared by the util-side index and project-side cases.
///
/// An expression is a "literal" when it is built only from constants (strings
/// without interpolation, numbers, bools, null, collections of literals,
/// constructor-like calls with literal args, enum/static constants). Anything
/// else (variables, mocks, time/random) is non-literal and makes a case opaque.
library;

import 'dart:convert';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:crypto/crypto.dart' show sha1;

const Set<String> _nonDeterministic = <String>{
  'now',
  'random',
  'nextInt',
  'nextDouble',
  'nextBool',
};
const Set<String> _numTypes = <String>{'double', 'int', 'num'};

bool _upperFirst(String s) =>
    s.isNotEmpty && s[0].toUpperCase() == s[0] && s[0].toLowerCase() != s[0];

String quoteDart(String v) {
  final b = StringBuffer("'");
  for (final r in v.runes) {
    switch (r) {
      case 0x27:
        b.write(r"\'");
      case 0x5c:
        b.write(r'\\');
      case 0x0a:
        b.write(r'\n');
      case 0x0d:
        b.write(r'\r');
      case 0x09:
        b.write(r'\t');
      case 0x24:
        b.write(r'\$');
      default:
        b.writeCharCode(r);
    }
  }
  return (b..write("'")).toString();
}

/// Canonical text of [e] when it is a pure literal, else null.
String? litText(Expression? e) {
  if (e == null) return null;
  if (e is ParenthesizedExpression) return litText(e.expression);
  if (e is AsExpression) return litText(e.expression);
  if (e is SimpleStringLiteral) return quoteDart(e.value);
  if (e is AdjacentStrings) {
    final b = StringBuffer();
    for (final s in e.strings) {
      if (s is! SimpleStringLiteral) return null;
      b.write(s.value);
    }
    return quoteDart(b.toString());
  }
  if (e is IntegerLiteral) return (e.value ?? e.literal.lexeme).toString();
  if (e is DoubleLiteral) return e.value.toString();
  if (e is BooleanLiteral) return e.value.toString();
  if (e is NullLiteral) return 'null';
  if (e is PrefixExpression && e.operator.lexeme == '-') {
    final o = e.operand;
    if (o is IntegerLiteral || o is DoubleLiteral) return '-${litText(o)}';
    return null;
  }
  if (e is ListLiteral) {
    final parts = <String>[];
    for (final el in e.elements) {
      if (el is! Expression) return null;
      final t = litText(el);
      if (t == null) return null;
      parts.add(t);
    }
    return '[${parts.join(', ')}]';
  }
  if (e is SetOrMapLiteral) {
    final parts = <String>[];
    for (final el in e.elements) {
      if (el is MapLiteralEntry) {
        final k = litText(el.key);
        final v = litText(el.value);
        if (k == null || v == null) return null;
        parts.add('$k: $v');
      } else if (el is Expression) {
        final t = litText(el);
        if (t == null) return null;
        parts.add(t);
      } else {
        return null;
      }
    }
    return '{${parts.join(', ')}}';
  }
  if (e is PrefixedIdentifier) {
    final pre = e.prefix.name;
    if (_numTypes.contains(pre) || _upperFirst(pre))
      return '$pre.${e.identifier.name}';
    return null;
  }
  if (e is InstanceCreationExpression) {
    final args = _litArgs(e.argumentList);
    if (args == null) return null;
    return '${e.constructorName}(${args.join(', ')})';
  }
  if (e is MethodInvocation) {
    final name = e.methodName.name;
    if (_nonDeterministic.contains(name)) return null;
    final t = e.target;
    final isCtor =
        (t == null && _upperFirst(name)) ||
        (t is SimpleIdentifier && _upperFirst(t.name));
    if (!isCtor) return null;
    final args = _litArgs(e.argumentList);
    if (args == null) return null;
    return '${t == null ? '' : '${t.toSource()}.'}$name(${args.join(', ')})';
  }
  return null;
}

List<String>? _litArgs(ArgumentList l) {
  final out = <String>[];
  final named = <String>[];
  for (final a in l.arguments) {
    if (a is NamedExpression) {
      final t = litText(a.expression);
      if (t == null) return null;
      named.add('${a.name.label.name}: $t');
    } else {
      final t = litText(a);
      if (t == null) return null;
      out.add(t);
    }
  }
  named.sort();
  return <String>[...out, ...named];
}

/// Short stable hash (8 hex chars) of a normalised string.
String h8(String s) => sha1.convert(utf8.encode(s)).toString().substring(0, 8);

String hashInputs(List<String> inputs) => h8(inputs.join('\u0001'));

/// Input-class tags of one literal text (empty set = nothing special).
Set<String> literalClasses(String t) {
  final c = <String>{};
  if (t == 'null') return <String>{'null'};
  if (t == "''" || t == '[]' || t == '{}') return <String>{'empty'};
  if (t == '0' || t == '0.0') c.add('zero');
  if (t.startsWith('-') && t.length > 1 && RegExp(r'^-[0-9]').hasMatch(t))
    c.add('negative');
  if (t == 'double.nan' || t.contains('infinity')) c.add('special-number');
  if (RegExp(r'^-?[0-9]+$').hasMatch(t) && t.replaceAll('-', '').length >= 10)
    c.add('large-number');
  if (t.startsWith("'")) {
    final inner = t.substring(1, t.length - 1);
    if (inner.trim().isEmpty) c.add('whitespace');
    if (inner.runes.any((r) => r > 127)) c.add('unicode');
    if (inner.contains(r'\n')) c.add('multiline');
    if (inner.length >= 100) c.add('long');
    if (inner.length == 1) c.add('single-char');
  } else if (t.startsWith('[') && t.length > 2 && !t.contains(',')) {
    c.add('single-element');
  }
  return c;
}

Set<String> inputClasses(List<String> inputs, String out) {
  final c = <String>{};
  for (final i in inputs) {
    c.addAll(literalClasses(i));
  }
  if (out.startsWith('throws')) c.add('error');
  return c;
}
