/// Template matching over canonical token streams.
library;

import '../normalize/normalize.dart';
import 'guards.dart';

const Set<String> _reserved = <String>{
  'if', 'else', 'for', 'while', 'do', 'return', 'switch', 'case', 'default', //
  'break', 'continue', 'class', 'import', 'export', 'in', 'is', 'as', 'new',
  'var', 'final', 'const', 'void', 'try', 'catch', 'finally', 'throw',
};

const Set<String> _litKinds = <String>{'STR', 'STRI', 'INT', 'DBL'};

/// A compiled template (e.g. `$1.startsWith($2) ? $1 : $2 + $1`).
class CompiledPattern {
  CompiledPattern._(this.tokens, this.source, this.looseTop, this.isStatement)
    : holes = <String?>[for (final t in tokens) _holeName(t.text)],
      level = _topLevel(tokens),
      topOp = _topOp(tokens);

  static final RegExp _stmtStart = RegExp(
    r'^(if|for|while|do|switch|try|return|throw|final|var|const|late|break|continue|assert)\b',
  );

  /// Compiles [template]; returns null when it cannot be tokenised.
  ///
  /// Statement templates (ending in `;`, or starting with a statement keyword)
  /// are parsed as statements. Everything else is an expression; expressions
  /// that start or end with a brace (map/set literals) are parsed as the
  /// initializer of a variable so the braces are not read as a block.
  static CompiledPattern? compile(String template) {
    final t = template.trim();
    final isStatement = t.endsWith(';') || _stmtStart.hasMatch(t);
    final braceExpr = !isStatement && (t.startsWith('{') || t.endsWith('}'));
    final needsSemi = braceExpr || !(t.endsWith(';') || t.endsWith('}'));
    final prefix = braceExpr ? '_p = ' : '';
    final src = 'f(){ $prefix$template${needsSemi ? ';' : ''}\n}';
    final u = normalizeSource(
      src,
      options: const NormalizeOptions(renameLocals: false),
    );
    // Drop synthetic (zero-width) recovery tokens.
    var toks = u.tokens.where((x) => x.end > x.offset).toList();
    if (toks.length < 6) return null;
    toks = toks.sublist(4, toks.length - 1); // drop `f ( ) {` and `}`
    if (braceExpr) {
      // `var _p =` is normalised to `_p =` (var dropped) or `var _p =`.
      final eq = toks.indexWhere((x) => x.text == '=');
      if (eq < 0) return null;
      toks = toks.sublist(eq + 1);
    }
    if (needsSemi && toks.isNotEmpty && toks.last.text == ';') {
      toks = toks.sublist(0, toks.length - 1);
    }
    if (toks.isEmpty) return null;
    var depth = 0;
    var loose = false;
    for (final t in toks) {
      if (t.text == '(' || t.text == '[' || t.text == '{') depth++;
      if (t.text == ')' || t.text == ']' || t.text == '}') depth--;
      if (depth == 0 && (t.text == '?' || t.text == '??' || t.text == '||'))
        loose = true;
    }
    return CompiledPattern._(toks, src, loose, isStatement);
  }

  final List<CanonToken> tokens;
  final String source;

  /// Per pattern token: hole letter (`1`..`F`) or null (no RegExp per compare).
  final List<String?> holes;

  /// Lowest depth-0 operator precedence of the pattern (100 = none).
  final int level;

  /// The depth-0 operator with that lowest precedence (`||`, `&&`, ...) or ''.
  final String topOp;

  /// True when the pattern's top-level operator binds no tighter than `||`
  /// (`||`, `?:`, `??`), so it must not be cut out of a `&&` chain.
  final bool looseTop;

  /// True for statement templates (match span ends at `;` or `}` itself).
  final bool isStatement;
}

String _topOp(List<CanonToken> toks) {
  final lv = _topLevel(toks);
  if (lv == 100) return '';
  var depth = 0;
  for (final t in toks) {
    if (t.text == '(' || t.text == '[' || t.text == '{') depth++;
    if (t.text == ')' || t.text == ']' || t.text == '}') depth--;
    if (depth == 0 && (_prec[t.text] ?? 0) == lv) return t.text;
  }
  return '';
}

String? _holeName(String t) {
  if (t.length != 2 || t.codeUnitAt(0) != 0x24) return null;
  final c = t.codeUnitAt(1);
  return ((c >= 0x31 && c <= 0x39) || (c >= 0x41 && c <= 0x46)) ? t[1] : null;
}

bool _isIdent(String s) {
  if (s.isEmpty) return false;
  for (var i = 0; i < s.length; i++) {
    final c = s.codeUnitAt(i);
    final ok =
        c == 0x24 ||
        c == 0x5F ||
        (c >= 0x41 && c <= 0x5A) ||
        (c >= 0x61 && c <= 0x7A) ||
        (i > 0 && c >= 0x30 && c <= 0x39);
    if (!ok) return false;
  }
  return true;
}

bool _startsDigit(String s) =>
    s.isNotEmpty && s.codeUnitAt(0) >= 0x30 && s.codeUnitAt(0) <= 0x39;

/// A successful match: token range `[start, end)` and captured text.
class TokenMatch {
  TokenMatch(
    this.start,
    this.end,
    this.captures, [
    this.spans = const <String, (int, int)>{},
  ]);
  final int start;
  final int end;
  final Map<String, String> captures;

  /// Token range `[from, to)` of each captured hole (for receiver ranges).
  final Map<String, (int, int)> spans;
}

const Set<String> _before = <String>{
  '(', '[', '{', ',', ';', '=', '=>', 'return', ':', '?', '&&', '||', '}', //
  'else', '...', '+=', '-=', 'await', 'throw',
};
const Set<String> _after = <String>{
  ')',
  ']',
  '}',
  ',',
  ';',
  ':',
  '?',
  '&&',
  '||',
};

/// Finds non-overlapping matches of [pattern] in [unit]. Optional [guards]
/// (see `guards.dart`) veto matches whose captures are unsuitable.
List<TokenMatch> findMatches(
  NormalizedUnit unit,
  CompiledPattern pattern, {
  Map<String, dynamic>? guards,
}) {
  final out = <TokenMatch>[];
  final toks = unit.tokens;
  var i = 0;
  while (i < toks.length) {
    final caps = <String, String>{};
    final spans = <String, (int, int)>{};
    final end = _match(unit, pattern, 0, i, caps, spans);
    if (end > i &&
        _boundaryOk(unit, pattern, i, end) &&
        unit.slicePairsBalanced(toks[i].offset, toks[end - 1].end) &&
        (guards == null || guards.isEmpty || guardsPass(guards, caps))) {
      out.add(TokenMatch(i, end, caps, spans));
      i = end;
    } else {
      i++;
    }
  }
  return out;
}

/// Dart binary-operator precedence (higher binds tighter); 0 = not an operator.
const Map<String, int> _prec = <String, int>{
  '?': 1, ':': 1, '??': 2, '||': 3, '&&': 4, '==': 5, '!=': 5, //
  '<': 6, '>': 6, '<=': 6, '>=': 6, 'is': 6, 'as': 6, '|': 7, '^': 8, '&': 9,
  '<<': 10,
  '>>': 10,
  '>>>': 10,
  '+': 11,
  '-': 12,
  '*': 13,
  '/': 13,
  '%': 13,
  '~/': 13,
};

/// Lowest precedence of an operator at bracket depth 0 of [toks] (prefix
/// operators and `-`/`+` unary positions ignored); 100 when there is none.
int _topLevel(List<CanonToken> toks) {
  var depth = 0;
  var lowest = 100;
  for (var i = 0; i < toks.length; i++) {
    final t = toks[i].text;
    if (t == '(' || t == '[' || t == '{') depth++;
    if (t == ')' || t == ']' || t == '}') depth--;
    if (depth != 0) continue;
    var lv = _prec[t] ?? 0;
    if (t == '..' || t == '?..') lv = 1;
    if (lv == 0) continue;
    if ((t == '-' || t == '+') &&
        (i == 0 || (_prec[toks[i - 1].text] ?? 0) > 0))
      continue; // unary
    if (lv < lowest) lowest = lv;
  }
  return lowest;
}

/// Precedence of the operator token that sits next to a match (0 = the
/// neighbour is a bracket/separator/statement boundary that accepts anything).
int _ctxLevel(String t) => switch (t) {
  '&&' => 4,
  '||' => 3,
  '?' => 1,
  _ => 0,
};

bool _boundaryOk(NormalizedUnit u, CompiledPattern pat, int s, int e) {
  final toks = u.tokens;
  final level = pat.level;
  if (s > 0) {
    final b = toks[s - 1].text;
    if (!_before.contains(b)) return false;
    if (!pat.isStatement) {
      // `await a ?? ''` is `(await a) ?? ''`: only operand-like patterns survive.
      if (b == 'await' && level < 100) return false;
      final l = (b == ':' || b == '?') ? 0 : _ctxLevel(b);
      if (l > 0 && level <= l) {
        // Same associative boolean operator on the left (`x || a || b`) is
        // value- and short-circuit-equivalent, so it is allowed.
        if (!(level == l && (b == '||' || b == '&&') && pat.topOp == b))
          return false;
      }
    }
  }
  final last = pat.tokens.last.text;
  if (pat.isStatement && (last == ';' || last == '}')) {
    // `if (c) a; else b;` must not lose its `else`.
    if (e < toks.length && toks[e].text == 'else') return false;
    return true;
  }
  if (e < toks.length) {
    final n = toks[e].text;
    if (!_after.contains(n)) return false;
    if (!pat.isStatement) {
      final r = _ctxLevel(n);
      // `a || b && c` / `c ? x : y ? z : w`: the neighbour binds into our last operand.
      if (r > 0 &&
          level <= r &&
          !(level == r && (n == '||' || n == '&&') && pat.topOp == n))
        return false;
    }
  }
  return true;
}

String _raw(NormalizedUnit u, int i) => u.source
    .substring(u.tokens[i].offset, u.tokens[i].end)
    .replaceAll('"', "'");

String _capText(NormalizedUnit u, int from, int to) => u.textOf(from, to);

String _norm(String s) => s.replaceAll(RegExp(r'\s+'), '');

int _match(
  NormalizedUnit u,
  CompiledPattern pat,
  int pi,
  int ti,
  Map<String, String> caps, [
  Map<String, (int, int)>? spans,
]) {
  final p = pat.tokens;
  final toks = u.tokens;
  if (pi == p.length) return ti;
  final pt = p[pi];
  final name = pat.holes[pi];
  if (name != null) {
    final isArg = name.codeUnitAt(0) >= 0x41;
    // Look-ahead: the next concrete pattern token must follow the capture.
    final nextConcrete = pi + 1 < p.length && pat.holes[pi + 1] == null
        ? p[pi + 1].text
        : null;
    final ends = isArg ? _argEnds(toks, ti) : _operandEnds(u, ti);
    for (var k = ends.length - 1; k >= 0; k--) {
      final e = ends[k];
      if (nextConcrete != null &&
          (e >= toks.length || toks[e].text != nextConcrete))
        continue;
      final text = _capText(u, ti, e);
      final prior = caps[name];
      if (prior != null && _norm(prior) != _norm(text)) continue;
      final saved = prior;
      final savedSpan = spans?[name];
      caps[name] = text;
      spans?[name] = (ti, e);
      final r = _match(u, pat, pi + 1, e, caps, spans);
      if (r >= 0) return r;
      if (saved == null) {
        caps.remove(name);
        spans?.remove(name);
      } else {
        caps[name] = saved;
        if (savedSpan != null) spans?[name] = savedSpan;
      }
    }
    return -1;
  }
  if (ti >= toks.length) return -1;
  final tt = toks[ti];
  if (tt.text != pt.text) return -1;
  if (_litKinds.contains(pt.text)) {
    final pr = pat.source.substring(pt.offset, pt.end).replaceAll('"', "'");
    if (pr != _raw(u, ti)) return -1;
  }
  return _match(u, pat, pi + 1, ti + 1, caps, spans);
}

/// Ends (exclusive, ascending) of postfix-chain operands starting at [i].
List<int> _operandEnds(NormalizedUnit u, int i) {
  final toks = u.tokens;
  if (i >= toks.length) return const <int>[];
  final first = toks[i].text;
  var j = i;
  if (first == '(') {
    final c = _balanced(toks, i);
    if (c < 0) return const <int>[];
    j = c;
  } else if (_litKinds.contains(first) ||
      _startsDigit(first) ||
      first == "''") {
    j = i + 1;
  } else if (_isIdent(first) && !_reserved.contains(first)) {
    j = i + 1;
  } else {
    return const <int>[];
  }
  final ends = <int>[j];
  while (j < toks.length) {
    final t = toks[j].text;
    if ((t == '.' || t == '?.') &&
        j + 1 < toks.length &&
        _isIdent(toks[j + 1].text)) {
      j += 2;
    } else if (t == '(' || t == '[') {
      final c = _balanced(toks, j);
      if (c < 0) break;
      j = c;
    } else {
      break;
    }
    ends.add(j);
  }
  return ends;
}

/// Index just past the bracket group opening at [i], or -1.
int _balanced(List<CanonToken> toks, int i) {
  var depth = 0;
  for (var j = i; j < toks.length; j++) {
    final t = toks[j].text;
    if (t == '(' || t == '[' || t == '{') depth++;
    if (t == ')' || t == ']' || t == '}') {
      depth--;
      if (depth == 0) return j + 1;
    }
  }
  return -1;
}

/// Maximal argument expression from [i] (single candidate).
List<int> _argEnds(List<CanonToken> toks, int i) {
  var depth = 0;
  var j = i;
  while (j < toks.length) {
    final t = toks[j].text;
    if (t == '(' || t == '[' || t == '{') {
      depth++;
    } else if (t == ')' || t == ']' || t == '}') {
      if (depth == 0) break;
      depth--;
    } else if (depth == 0 && (t == ',' || t == ';')) {
      break;
    }
    j++;
  }
  return j > i ? <int>[j] : const <int>[];
}

/// Substitutes `$N` holes in [template] with [caps]. A capture that is already
/// fully parenthesised is not wrapped in a second pair when the template puts
/// its own bare parentheses around the hole (`!($3)` with `$3` = `(a && b)`).
String applyTemplate(String template, Map<String, String> caps) {
  return template.replaceAllMapped(RegExp(r'(\(\s*)?\$([1-9A-F])(\s*\))?'), (
    m,
  ) {
    final cap = caps[m.group(2)];
    if (cap == null) return m.group(0)!;
    final open = m.group(1);
    final close = m.group(3);
    if (open != null && close != null && _fullyParenthesised(cap.trim()))
      return cap.trim();
    return '${open ?? ''}$cap${close ?? ''}';
  });
}

bool _fullyParenthesised(String s) {
  if (s.length < 2 || !s.startsWith('(') || !s.endsWith(')')) return false;
  var depth = 0;
  for (var i = 0; i < s.length; i++) {
    final c = s[i];
    if (c == '(' || c == '[' || c == '{') depth++;
    if (c == ')' || c == ']' || c == '}') {
      depth--;
      if (depth == 0 && i != s.length - 1) return false;
    }
    // `(a, b)` is a record, not a grouping: keep its parentheses.
    if (c == ',' && depth == 1) return false;
  }
  return depth == 0;
}
