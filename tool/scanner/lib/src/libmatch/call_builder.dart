/// Turns a unification into the exact replacement call, with the conservative
/// side-effect, default-value and declared-type checks.
library;

import 'util_model.dart';

/// Result of planning a replacement call.
class CallPlan {
  CallPlan.ok(this.call, this.args, this.omitted) : reject = null;
  CallPlan.rejected(this.reject)
    : call = '',
      args = const <String>[],
      omitted = const <String>[];

  final String call;

  /// Rendered arguments (receiver excluded), e.g. `[5, name: x]`.
  final List<String> args;

  /// Parameters left to their util default.
  final List<String> omitted;
  final String? reject;

  bool get ok => reject == null;
}

/// One bound hole: project source text plus its canonical tokens.
class BoundHole {
  const BoundHole(this.text, this.tokens);
  final String text;
  final List<String> tokens;
}

const Set<String> _binaryOps = <String>{
  '+',
  '-',
  '*',
  '/',
  '~/',
  '%',
  '<<',
  '>>',
  '>>>',
  '&',
  '|',
  '^',
  '&&',
  '||',
  '??',
  '?',
  ':',
  '==',
  '!=',
  '<',
  '>',
  '<=',
  '>=',
  'as',
  'is',
  '=',
  '..',
  '?..',
  '+=',
  '-=',
  '*=',
  '/=',
  '??=',
  '=>',
};

const Set<String> _prefixOps = <String>{
  '!',
  '-',
  '~',
  'await',
  '++',
  '--',
  'throw',
};

/// True when [t] (a bound expression) must be parenthesised to be used as the
/// receiver of a call or access.
bool needsParens(List<String> t) {
  if (t.isEmpty) return false;
  if (_prefixOps.contains(t.first)) return true;
  var depth = 0;
  for (var i = 0; i < t.length; i++) {
    final x = t[i];
    if (x == '(' || x == '[' || x == '{') {
      depth++;
    } else if (x == ')' || x == ']' || x == '}') {
      depth--;
    } else if (depth == 0 && _binaryOps.contains(x)) {
      if ((x == '<' || x == '>') && _looksGeneric(t, i)) continue;
      return true;
    }
  }
  return false;
}

bool _looksGeneric(List<String> t, int i) {
  // `List<int>[]`, `Map<String, int>{}`: a `<` right after a type name.
  if (t[i] != '<') return false;
  var d = 0;
  for (var j = i; j < t.length; j++) {
    if (t[j] == '<') d++;
    if (t[j] == '>') {
      d--;
      if (d == 0) return true;
    }
    if (t[j] == ';' || t[j] == '(' || t[j] == '&&') return false;
  }
  return false;
}

/// Method / getter names treated as side-effect free (a repeated evaluation is
/// not observable).
const Set<String> _pureCalls = <String>{
  'trim',
  'trimLeft',
  'trimRight',
  'toLowerCase',
  'toUpperCase',
  'toString',
  'substring',
  'split',
  'contains',
  'startsWith',
  'endsWith',
  'replaceAll',
  'replaceFirst',
  'padLeft',
  'padRight',
  'toList',
  'toSet',
  'join',
  'sublist',
  'indexOf',
  'lastIndexOf',
  'abs',
  'round',
  'floor',
  'ceil',
  'truncate',
  'toInt',
  'toDouble',
  'compareTo',
  'map',
  'where',
  'skip',
  'take',
  'reversed',
  'toIso8601String',
  'isBefore',
  'isAfter',
  'difference',
  'add',
  'subtract',
  'containsKey',
  'containsValue',
  'elementAt',
  'firstWhere',
  'any',
  'every',
  'fold',
  'reduce',
  'tryParse',
  'parse',
  'length',
  'toStringAsFixed',
  'codeUnitAt',
  'runes',
  'characters',
};

/// Conservative purity test on canonical tokens of a bound expression.
bool isPure(List<String> t) {
  for (var i = 0; i < t.length; i++) {
    final x = t[i];
    if (x == '++' ||
        x == '--' ||
        x == 'await' ||
        x == 'throw' ||
        x == 'new' ||
        x == 'yield')
      return false;
    if (x == '=' ||
        x == '+=' ||
        x == '-=' ||
        x == '*=' ||
        x == '/=' ||
        x == '??=' ||
        x == '~/=' ||
        x == '%=') {
      return false;
    }
    if (x == '(' && i > 0) {
      final prev = t[i - 1];
      final isCallee =
          prev != ')' && prev != ']' && prev != '(' && !_isOperatorish(prev);
      if (isCallee) {
        final c = prev.isEmpty ? 0 : prev.codeUnitAt(0);
        final constructorLike = c >= 0x41 && c <= 0x5a; // Type(...)
        if (!constructorLike && !_pureCalls.contains(prev)) return false;
      } else if (prev == ')' || prev == ']') {
        return false; // calling a call result
      }
    }
  }
  return true;
}

bool _isOperatorish(String s) =>
    _binaryOps.contains(s) ||
    s == ',' ||
    s == ';' ||
    s == '{' ||
    s == '[' ||
    s == '=>' ||
    s == '!' ||
    s == '?' ||
    s == ':';

// ---------------------------------------------------------------------------
// Declared-type compatibility (syntactic; types are not resolved)

const Set<String> _coreTypes = <String>{
  'String',
  'int',
  'double',
  'num',
  'bool',
  'List',
  'Map',
  'Set',
  'Iterable',
  'DateTime',
  'Duration',
  'Uri',
  'RegExp',
  'Object',
  'dynamic',
  'Runes',
  'StringBuffer',
};

String _base(String t) {
  var s = t.trim();
  final lt = s.indexOf('<');
  if (lt >= 0) s = s.substring(0, lt);
  if (s.endsWith('?')) s = s.substring(0, s.length - 1);
  return s;
}

bool _isNullable(String t) => t.trim().endsWith('?');

/// Reason a value declared as [projType] cannot be passed where [utilType]
/// is expected, or null when compatible / unknown.
String? typeConflict(
  String utilType,
  String projType,
  Set<String> utilTypeParams,
) {
  final ub = _base(utilType);
  final pb = _base(projType);
  if (ub == 'dynamic' ||
      ub == 'Object' ||
      utilTypeParams.contains(ub) ||
      pb == 'dynamic')
    return null;
  if (_isNullable(projType) && !_isNullable(utilType) && ub != 'Object') {
    return 'nullable $projType passed to non-nullable $utilType';
  }
  if (!_coreTypes.contains(ub) || !_coreTypes.contains(pb)) return null;
  if (ub == pb) return null;
  const iterables = <String>{'List', 'Set', 'Iterable'};
  if (ub == 'Iterable' && iterables.contains(pb)) return null;
  if (ub == 'num' && (pb == 'int' || pb == 'double')) return null;
  if (pb == 'Object') return null;
  return '$projType is not a $utilType';
}

// ---------------------------------------------------------------------------
// Planning

/// Builds the replacement call for [m] from the hole bindings in [holes]
/// (hole index -> binding; index 0 is the receiver for instance members).
///
/// [uses] is the number of template uses per hole; [conditionalUse] flags holes
/// whose first use sits behind a conditional / lazily evaluated construct.
CallPlan planCall(
  UtilMember m,
  Map<int, BoundHole> holes,
  List<int> uses,
  List<bool> conditionalUse, {
  Map<String, String> declTypeOf = const <String, String>{},
}) {
  final off = m.hasReceiver ? 1 : 0;
  var impure = 0;
  for (final e in holes.entries) {
    final h = e.value;
    if (!isPure(h.tokens)) {
      impure++;
      if (uses[e.key] > 1)
        return CallPlan.rejected(
          'side-effecting argument would be evaluated once instead of ${uses[e.key]} times',
        );
      if (conditionalUse[e.key])
        return CallPlan.rejected(
          'side-effecting argument is evaluated conditionally in the util',
        );
    }
  }
  if (impure > 1)
    return CallPlan.rejected(
      'several side-effecting arguments could be reordered',
    );

  // Declared-type check on single-identifier bindings.
  final tp = m.typeParams.toSet();
  for (final e in holes.entries) {
    final h = e.value;
    if (h.tokens.length != 1) continue;
    final dt = declTypeOf[h.text];
    if (dt == null) continue;
    final String want;
    if (m.hasReceiver && e.key == 0) {
      want = m.receiverType;
    } else {
      final pi = e.key - off;
      if (pi < 0 || pi >= m.params.length) continue;
      want = m.params[pi].type;
    }
    final c = typeConflict(want, dt, tp);
    if (c != null) return CallPlan.rejected('type mismatch: $c');
  }

  String recv = '';
  if (m.hasReceiver) {
    final r = holes[0];
    if (r == null) return CallPlan.rejected('receiver not bound');
    recv = needsParens(r.tokens) ? '(${r.text})' : r.text;
  }

  final positional = <String>[];
  final named = <String>[];
  final omitted = <String>[];
  // Collect rendered values; trailing optional positionals matching defaults
  // are dropped.
  final values = <String?>[];
  for (var i = 0; i < m.params.length; i++) {
    final p = m.params[i];
    final b = holes[i + off];
    if (b == null) {
      if (p.required)
        return CallPlan.rejected(
          'required parameter `${p.name}` is not used by the util body',
        );
      values.add(null);
      continue;
    }
    if (p.hasDefault && _sameValue(b.text, p.defaultText!)) {
      values.add(null);
      omitted.add(p.name);
      continue;
    }
    values.add(b.text);
  }
  // Positional: drop trailing nulls; fill middle gaps from defaults.
  var lastPos = -1;
  for (var i = 0; i < m.params.length; i++) {
    if (!m.params[i].named && values[i] != null) lastPos = i;
  }
  for (var i = 0; i < m.params.length; i++) {
    final p = m.params[i];
    if (p.named) {
      if (values[i] != null) named.add('${p.name}: ${values[i]}');
    } else if (i <= lastPos) {
      var v = values[i];
      if (v == null) {
        if (p.hasDefault) {
          v = p.defaultText;
        } else if (p.nullable) {
          v = 'null';
        } else {
          return CallPlan.rejected(
            'cannot skip positional parameter `${p.name}`',
          );
        }
      }
      positional.add(v!);
    }
  }
  final args = <String>[...positional, ...named];
  final String call;
  switch (m.kind) {
    case UtilKind.getter:
      call = '$recv.${m.name}';
    case UtilKind.method:
      call = '$recv.${m.name}(${args.join(', ')})';
    case UtilKind.staticMethod:
      call = '${m.container}.${m.name}(${args.join(', ')})';
    case UtilKind.function:
      call = '${m.name}(${args.join(', ')})';
  }
  return CallPlan.ok(call, args, omitted);
}

bool _sameValue(String a, String b) {
  if (a == b) return true;
  return litValue(a) == litValue(b) &&
      (a.startsWith("'") || a.startsWith('"')) &&
      (b.startsWith("'") || b.startsWith('"'));
}

/// For each hole: true when its first template use is behind `?`, `&&`, `||`,
/// `??`, `?.`, a loop/closure arrow (lazily or repeatedly evaluated).
List<bool> conditionalUses(UtilMember m) {
  final out = List<bool>.filled(m.holeNames.length, false);
  final seen = List<bool>.filled(m.holeNames.length, false);
  var lazy = false;
  const lazyTokens = <String>{
    '?',
    '&&',
    '||',
    '??',
    '?.',
    '=>',
    'for',
    'while',
    'if',
  };
  for (var i = 0; i < m.tokens.length; i++) {
    final h = m.holeOfToken[i];
    if (h >= 0 && h < out.length && !seen[h]) {
      seen[h] = true;
      out[h] = lazy;
    }
    // A conditional construct makes everything after it conditional, except
    // the condition operand directly after `if (` which runs first.
    if (lazyTokens.contains(m.tokens[i]) && m.tokens[i] != 'if') lazy = true;
    if (m.tokens[i] == 'if' || m.tokens[i] == 'for' || m.tokens[i] == 'while') {
      // statements before the first control-flow keyword are unconditional;
      // the keyword's own condition runs first, so only mark what follows `)`.
      var depth = 0;
      var j = i + 1;
      while (j < m.tokens.length) {
        final x = m.tokens[j];
        if (x == '(') depth++;
        if (x == ')') {
          depth--;
          if (depth == 0) break;
        }
        final hh = m.holeOfToken[j];
        if (hh >= 0 && hh < out.length && !seen[hh]) {
          seen[hh] = true;
          out[hh] = lazy;
        }
        j++;
      }
      lazy = true;
    }
  }
  return out;
}
