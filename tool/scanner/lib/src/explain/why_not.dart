/// `why-not <rule> <file>:<line>` : nearest-miss alignment.
library;

import '../catalog/catalog.dart';
import '../match/token_matcher.dart';
import '../normalize/normalize.dart';

/// Where alignment of a rule against the code stopped.
class NearMiss {
  NearMiss({
    required this.ruleId,
    required this.startToken,
    required this.matched,
    required this.patternLength,
    required this.expected,
    required this.actual,
    required this.reason,
    required this.line,
  });
  final String ruleId;
  final int startToken;

  /// Pattern tokens consumed before the first failure.
  final int matched;
  final int patternLength;
  final String expected;
  final String actual;

  /// `token`, `hole`, `literal`, `boundary`, `end-of-file`, `matches`.
  final String reason;
  final int line;

  double get score => patternLength == 0 ? 0 : matched / patternLength;

  @override
  String toString() => reason == 'matches'
      ? '$ruleId: pattern matches at line $line (use explain)'
      : '$ruleId: ${(score * 100).round()}% aligned at line $line; token ${matched + 1}/$patternLength '
            'expected `$expected` but found `$actual` ($reason)';
}

final RegExp _hole = RegExp(r'^\$([1-9A-F])$');
final RegExp _ident = RegExp(r'^[\$A-Za-z_][\$\w]*$');

class _Best {
  int depth = -1;
  String expected = '';
  String actual = '';
  String reason = 'token';
  bool full = false;
}

/// Aligns [pat] starting at every token of the lines `[line-window, line+window]`
/// and returns the best attempt. A full alignment that [findMatches] still
/// rejects is reported as a `boundary` miss.
NearMiss? nearestMiss(
  NormalizedUnit unit,
  CatalogEntry rule,
  CompiledPattern pat,
  int line, {
  int window = 1,
}) {
  NearMiss? best;
  final real = findMatches(
    unit,
    pat,
    guards: rule.guards,
  ).map((m) => m.start).toSet();
  for (var i = 0; i < unit.tokens.length; i++) {
    final l = unit.lineInfo.getLocation(unit.tokens[i].offset).lineNumber;
    if (l < line - window || l > line + window) continue;
    final b = _Best();
    _align(unit, pat, 0, i, b);
    var reason = b.reason;
    var matched = b.depth < 0 ? 0 : b.depth;
    if (b.full) {
      if (real.contains(i)) {
        return NearMiss(
          ruleId: rule.id,
          startToken: i,
          matched: pat.tokens.length,
          patternLength: pat.tokens.length,
          expected: '',
          actual: '',
          reason: 'matches',
          line: l,
        );
      }
      reason = 'boundary';
      matched = pat.tokens.length;
      b.expected = 'token before/after in the allowed set';
      b.actual = i > 0 ? unit.tokens[i - 1].text : '(start)';
    }
    final cand = NearMiss(
      ruleId: rule.id,
      startToken: i,
      matched: matched,
      patternLength: pat.tokens.length,
      expected: b.expected,
      actual: b.actual,
      reason: reason,
      line: l,
    );
    if (best == null || cand.matched > best.matched) best = cand;
  }
  return best;
}

/// Ranks all token rules by alignment; returns the top [limit].
List<NearMiss> closestRules(
  NormalizedUnit unit,
  List<CatalogEntry> catalog,
  int line, {
  int limit = 3,
}) {
  final out = <NearMiss>[];
  for (final e in catalog) {
    if (!e.isMatchable || e.matcher != 'tokens') continue;
    final p = CompiledPattern.compile(e.pattern);
    if (p == null) continue;
    final n = nearestMiss(unit, e, p, line);
    if (n != null) out.add(n);
  }
  out.sort((a, b) => b.score.compareTo(a.score));
  return out.take(limit).toList();
}

/// Backtracking aligner mirroring token_matcher's hole semantics (operand
/// holes = postfix chains, argument holes = up to `,`/`;`/closer) but
/// recording the deepest pattern index reached instead of just failing.
bool _align(NormalizedUnit u, CompiledPattern pat, int pi, int ti, _Best best) {
  if (pi > best.depth) best.depth = pi;
  if (pi == pat.tokens.length) {
    best.full = true;
    return true;
  }
  final pt = pat.tokens[pi];
  final toks = u.tokens;
  void miss(String why, String actual) {
    if (pi >= best.depth && !best.full) {
      best.expected = pt.text;
      best.actual = actual;
      best.reason = why;
    }
  }

  final h = _hole.firstMatch(pt.text);
  if (h != null) {
    final isArg = h.group(1)!.codeUnitAt(0) >= 0x41;
    final ends = isArg ? _argEnd(toks, ti) : _operandEnds(toks, ti);
    if (ends.isEmpty) {
      miss('hole', ti < toks.length ? toks[ti].text : '(eof)');
      return false;
    }
    for (final e in ends.reversed) {
      if (_align(u, pat, pi + 1, e, best)) return true;
    }
    return false;
  }
  if (ti >= toks.length) {
    miss('end-of-file', '(eof)');
    return false;
  }
  if (toks[ti].text != pt.text) {
    miss('token', toks[ti].text);
    return false;
  }
  return _align(u, pat, pi + 1, ti + 1, best);
}

int _close(List<CanonToken> t, int i) {
  var d = 0;
  for (var j = i; j < t.length; j++) {
    final x = t[j].text;
    if (x == '(' || x == '[' || x == '{') d++;
    if (x == ')' || x == ']' || x == '}') {
      d--;
      if (d == 0) return j + 1;
    }
  }
  return -1;
}

List<int> _operandEnds(List<CanonToken> t, int i) {
  if (i >= t.length) return const [];
  var j = i;
  final f = t[i].text;
  if (f == '(') {
    j = _close(t, i);
    if (j < 0) return const [];
  } else if (_ident.hasMatch(f) ||
      RegExp(r'^[0-9]').hasMatch(f) ||
      const {'STR', 'STRI', 'INT', 'DBL'}.contains(f)) {
    j = i + 1;
  } else {
    return const [];
  }
  final ends = [j];
  while (j < t.length) {
    final x = t[j].text;
    if ((x == '.' || x == '?.') &&
        j + 1 < t.length &&
        _ident.hasMatch(t[j + 1].text)) {
      j += 2;
    } else if (x == '(' || x == '[') {
      final c = _close(t, j);
      if (c < 0) break;
      j = c;
    } else {
      break;
    }
    ends.add(j);
  }
  return ends;
}

List<int> _argEnd(List<CanonToken> t, int i) {
  var d = 0;
  var j = i;
  while (j < t.length) {
    final x = t[j].text;
    if (x == '(' || x == '[' || x == '{') {
      d++;
    } else if (x == ')' || x == ']' || x == '}') {
      if (d == 0) break;
      d--;
    } else if (d == 0 && (x == ',' || x == ';')) {
      break;
    }
    j++;
  }
  return j > i ? [j] : const [];
}
