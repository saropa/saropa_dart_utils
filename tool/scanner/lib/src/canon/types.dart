/// Type facts for typed rules.
///
/// Typed rules (`Rule.typed`) only fire when a fact is PROVEN, never guessed:
/// - [TypeMode.none]: no facts, typed rules never run (pure syntactic mode).
/// - [TypeMode.declared]: facts from explicit annotations of parameters and
///   locals, literals and obvious derived types (`xs.length` is `int`).
///   Sound but incomplete: an unannotated `var`/`final` without a literal
///   initialiser is unknown.
/// - [TypeMode.resolved]: as declared, plus [TypeEnv.resolver] (static type
///   by source range from a resolved unit) consulted for identifiers.
library;

import 'convert.dart';
import 'ir.dart';

enum TypeMode { none, declared, resolved }

/// Collection receivers for which `isEmpty`/`length` agree.
const Set<String> collectionTypes = <String>{
  'String',
  'List',
  'Map',
  'Set',
  'Iterable',
};
const Set<String> numericTypes = <String>{'int', 'double', 'num'};

class TypeEnv {
  TypeEnv({
    this.mode = TypeMode.declared,
    this.declTypes = const <String, Ty>{},
    this.extensions = const <String, Set<String>>{},
    this.resolver,
  });

  final TypeMode mode;
  final Map<String, Ty> declTypes;

  /// Extension name -> member names (file-local extensions plus any supplied
  /// by the caller, e.g. the saropa_dart_utils extensions).
  final Map<String, Set<String>> extensions;

  /// Static type text for an identifier at a source range (resolved mode).
  final String? Function(int off, int end)? resolver;

  bool get typed => mode != TypeMode.none;

  bool isExtension(String type, String member) =>
      extensions[type]?.contains(member) ?? false;

  Ty? typeOf(N n0) {
    if (!typed) return null;
    final n = u(n0);
    switch (n.k) {
      case 'lit':
        return switch (n.ty) {
          'int' => const Ty('int'),
          'double' => const Ty('double'),
          'bool' => const Ty('bool'),
          'String' => const Ty('String'),
          _ => null,
        };
      case 'id':
        if (mode == TypeMode.resolved && resolver != null) {
          final r = resolver!(n.off, n.end);
          if (r != null) return Ty.parse(r);
        }
        return n.ty == 'L' ? declTypes[n.s] : null;
      case 'prop':
        final name = n.kids[1].t?.lex;
        if (name == 'isEmpty' || name == 'isNotEmpty') return const Ty('bool');
        if (name == 'length') {
          final t = typeOf(n.kids[0]);
          if (t != null && collectionTypes.contains(t.base))
            return const Ty('int');
        }
        return null;
      case 'not':
        return const Ty('bool');
      case 'bin':
        switch (n.s) {
          case '==' ||
                '!=' ||
                '<' ||
                '>' ||
                '<=' ||
                '>=' ||
                '&&' ||
                '||' ||
                'is' ||
                'is!':
            return const Ty('bool');
          case '+' || '-' || '*' || '~/' || '%':
            final a = typeOf(n.kids[0]);
            final b = typeOf(n.kids[1]);
            if (a == null || b == null || a.nullable || b.nullable) return null;
            if (a.base == 'String' && b.base == 'String' && n.s == '+')
              return const Ty('String');
            if (!numericTypes.contains(a.base) ||
                !numericTypes.contains(b.base)) return null;
            if (n.s == '~/') return const Ty('int');
            if (a.base == 'int' && b.base == 'int') return const Ty('int');
            if (a.base == 'double' || b.base == 'double')
              return const Ty('double');
            return const Ty('num');
          case '/':
            final a = typeOf(n.kids[0]);
            final b = typeOf(n.kids[1]);
            if (a != null &&
                b != null &&
                numericTypes.contains(a.base) &&
                numericTypes.contains(b.base)) {
              return const Ty('double');
            }
            return null;
        }
        return null;
      case 'un':
        if (n.s == '-') return typeOf(n.kids[0]);
        return null;
    }
    return null;
  }

  bool isNumeric(N n) {
    final t = typeOf(n);
    return t != null && !t.nullable && numericTypes.contains(t.base);
  }

  bool isInt(N n) {
    final t = typeOf(n);
    return t != null && !t.nullable && t.base == 'int';
  }

  /// True when [n] is known to be a non-null `bool`.
  bool isBool(N n0) {
    final n = u(n0);
    if (n.k == 'not') return true;
    if (n.k == 'lit') return n.ty == 'bool';
    if (n.k == 'bin') {
      return const <String>{
        '==',
        '!=',
        '<',
        '>',
        '<=',
        '>=',
        '&&',
        '||',
        'is',
        'is!',
      }.contains(n.s);
    }
    final t = typeOf(n);
    return t != null && !t.nullable && t.base == 'bool';
  }
}

/// Syntactic purity: no calls, assignments, increments or awaits. Property
/// reads are assumed to be side-effect free getters (documented caveat).
bool isPure(N n0) {
  final n = u(n0);
  switch (n.k) {
    case 'id' || 'lit' || 'none':
      return true;
    case 'prop':
      return isPure(n.kids[0]);
    case 'not':
      return isPure(n.kids[0]);
    case 'un':
      return (n.s == '-' || n.s == '~') && isPure(n.kids[0]);
    case 'bin':
      return n.s != 'as' && isPure(n.kids[0]) && isPure(n.kids[1]);
    case 'cond':
      return n.kids.every(isPure);
  }
  return false;
}

/// True when identifier [name] occurs anywhere in [n].
bool usesName(N n, String name) {
  if (n.k == 'id' && n.s == name) return true;
  if (n.k == 'tok' && n.t!.lex == name && n.t!.kind == kIdent) return true;
  if (n.k == 'param' && n.s == name) return true;
  for (final c in n.kids) {
    if (usesName(c, name)) return true;
  }
  return false;
}
