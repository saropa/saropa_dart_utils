/// Template matching over canonical token streams.
library;

import '../normalize/normalize.dart';

const Set<String> _reserved = <String>{
  'if', 'else', 'for', 'while', 'do', 'return', 'switch', 'case', 'default', //
  'break', 'continue', 'class', 'import', 'export', 'in', 'is', 'as', 'new',
  'var', 'final', 'const', 'void', 'try', 'catch', 'finally', 'throw',
};

final RegExp _holeRe = RegExp(r'^\$([1-9A-F])$');
final RegExp _identRe = RegExp(r'^[\$A-Za-z_][\$\w]*$');
const Set<String> _litKinds = <String>{'STR', 'STRI', 'INT', 'DBL'};

/// A compiled template (e.g. `$1.startsWith($2) ? $1 : $2 + $1`).
class CompiledPattern {
  CompiledPattern._(this.tokens, this.source, this.looseTop);

  /// Compiles [template]; returns null when it cannot be tokenised.
  static CompiledPattern? compile(String template) {
    final needsSemi = !(template.trimRight().endsWith(';') || template.trimRight().endsWith('}'));
    final src = 'f(){ $template${needsSemi ? ';' : ''}\n}';
    final u = normalizeSource(src, options: const NormalizeOptions(renameLocals: false));
    var toks = u.tokens;
    if (toks.length < 6) return null;
    toks = toks.sublist(4, toks.length - 1); // drop `f ( ) {` and `}`
    if (needsSemi && toks.isNotEmpty && toks.last.text == ';') {
      toks = toks.sublist(0, toks.length - 1);
    }
    if (toks.isEmpty) return null;
    var depth = 0;
    var loose = false;
    for (final t in toks) {
      if (t.text == '(' || t.text == '[' || t.text == '{') depth++;
      if (t.text == ')' || t.text == ']' || t.text == '}') depth--;
      if (depth == 0 && (t.text == '?' || t.text == '??')) loose = true;
    }
    return CompiledPattern._(toks, src, loose);
  }

  final List<CanonToken> tokens;
  final String source;

  /// True when the pattern's top-level operator binds looser than `&&`.
  final bool looseTop;
}

/// A successful match: token range `[start, end)` and captured text.
class TokenMatch {
  TokenMatch(this.start, this.end, this.captures);
  final int start;
  final int end;
  final Map<String, String> captures;
}

const Set<String> _before = <String>{
  '(', '[', '{', ',', ';', '=', '=>', 'return', ':', '?', '&&', '||', '}', //
  'else', '...', '+=', '-=', 'await', 'throw',
};
const Set<String> _after = <String>{')', ']', '}', ',', ';', ':', '?', '&&', '||'};

/// Finds non-overlapping matches of [pattern] in [unit].
List<TokenMatch> findMatches(NormalizedUnit unit, CompiledPattern pattern) {
  final out = <TokenMatch>[];
  final toks = unit.tokens;
  var i = 0;
  while (i < toks.length) {
    final caps = <String, String>{};
    final end = _match(unit, pattern, 0, i, caps);
    if (end > i && _boundaryOk(toks, pattern, i, end)) {
      out.add(TokenMatch(i, end, caps));
      i = end;
    } else {
      i++;
    }
  }
  return out;
}

bool _boundaryOk(List<CanonToken> toks, CompiledPattern pat, int s, int e) {
  if (s > 0) {
    final b = toks[s - 1].text;
    if (!_before.contains(b)) return false;
    if (pat.looseTop && (b == '&&' || b == '||')) return false;
  }
  final last = pat.tokens.last.text;
  if (last == ';' || last == '}') return true;
  if (e < toks.length && !_after.contains(toks[e].text)) return false;
  return true;
}

String _raw(NormalizedUnit u, int i) =>
    u.source.substring(u.tokens[i].offset, u.tokens[i].end).replaceAll('"', "'");

String _capText(NormalizedUnit u, int from, int to) =>
    u.textOf(from, to);

String _norm(String s) => s.replaceAll(RegExp(r'\s+'), '');

int _match(NormalizedUnit u, CompiledPattern pat, int pi, int ti, Map<String, String> caps) {
  final p = pat.tokens;
  final toks = u.tokens;
  if (pi == p.length) return ti;
  final pt = p[pi];
  final hole = _holeRe.firstMatch(pt.text);
  if (hole != null) {
    final name = hole.group(1)!;
    final isArg = name.codeUnitAt(0) >= 0x41;
    final ends = isArg ? _argEnds(toks, ti) : _operandEnds(u, ti);
    for (var k = ends.length - 1; k >= 0; k--) {
      final e = ends[k];
      final text = _capText(u, ti, e);
      final prior = caps[name];
      if (prior != null && _norm(prior) != _norm(text)) continue;
      final saved = prior;
      caps[name] = text;
      final r = _match(u, pat, pi + 1, e, caps);
      if (r >= 0) return r;
      if (saved == null) {
        caps.remove(name);
      } else {
        caps[name] = saved;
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
  return _match(u, pat, pi + 1, ti + 1, caps);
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
  } else if (_litKinds.contains(first) || RegExp(r'^[0-9]').hasMatch(first) || first == "''") {
    j = i + 1;
  } else if (_identRe.hasMatch(first) && !_reserved.contains(first)) {
    j = i + 1;
  } else {
    return const <int>[];
  }
  final ends = <int>[j];
  while (j < toks.length) {
    final t = toks[j].text;
    if ((t == '.' || t == '?.') && j + 1 < toks.length && _identRe.hasMatch(toks[j + 1].text)) {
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

/// Substitutes `$N` holes in [template] with [caps].
String applyTemplate(String template, Map<String, String> caps) {
  return template.replaceAllMapped(RegExp(r'\$([1-9A-F])'), (m) => caps[m.group(1)] ?? m.group(0)!);
}
