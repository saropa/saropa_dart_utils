/// Matches project source against the catalog and produces [Finding]s.
library;

import 'package:analyzer/dart/analysis/utilities.dart';

import '../catalog/catalog.dart';
import '../hash/hash.dart';
import '../models.dart';
import '../normalize/normalize.dart';
import 'guards.dart';
import 'lexer.dart';
import 'suppress.dart';
import 'token_matcher.dart';

/// A finding plus the data the resolved-type layer needs.
///
/// [receiverOffset]/[receiverLength] are absolute character offsets in the
/// scanned source of the receiver expression (hole `$1`), directly usable with
/// `TypeVerifier.receiverMatches(file, offset, length, receiverType)`.
/// Null when the rule has no `$1` hole (regex rules, pure literals).
class MatchedFinding {
  const MatchedFinding(this.finding, this.entry, this.captures, this.receiverOffset, this.receiverLength, this.receiverRange);
  final Finding finding;
  final CatalogEntry entry;
  final Map<String, String> captures;
  final int? receiverOffset;
  final int? receiverLength;
  final Range? receiverRange;

  String get receiverType => entry.receiverType;
}

/// Compiled, ready-to-run catalog.
class CatalogMatcher {
  CatalogMatcher(Iterable<CatalogEntry> entries) {
    for (final e in entries) {
      if (!e.isMatchable) continue;
      if (e.matcher == 'tokens') {
        final c = CompiledPattern.compile(e.pattern);
        if (c != null) {
          _tokens.add((e, c));
          _anchors.add(_anchorsOf(c));
        }
      } else {
        final re = compileCatalogRegex(e.pattern);
        if (re == null) {
          rejectedRules.add(e.id);
        } else {
          _regex.add((e, re));
          _regexLit.add(requiredLiteralOf(e.pattern));
        }
      }
    }
    _buildVocab();
  }

  /// Regex rules that look for text inside string literals (a quote, a
  /// character class `\[`, or `#` in the pattern, e.g. RegExp sources, ordinals,
  /// colors) may start inside strings; set the guard `matchInStrings` to
  /// true/false to override.
  static bool _matchesStringText(CatalogEntry e) {
    final g = e.guards['matchInStrings'];
    if (g is bool) return g;
    return RegExp('[\'"#]|\\\\\\[').hasMatch(e.pattern);
  }

  /// Ids of regex rules refused at load time (too long, nested quantifiers,
  /// or not a valid RegExp).
  final List<String> rejectedRules = <String>[];

  /// Files larger than this are not scanned (reported by the caller).
  static const int maxSourceChars = 4000000;

  /// Per-file wall-clock budget for matching (checked between rules and
  /// periodically inside a rule).
  static const Duration timeBudget = Duration(seconds: 60);

  final List<(CatalogEntry, CompiledPattern)> _tokens = [];
  final List<(CatalogEntry, RegExp)> _regex = [];

  /// Per regex rule: a literal substring every match must contain (null = none
  /// found). Checked with `indexOf` before running the (backtracking) RegExp.
  final List<String?> _regexLit = [];

  /// Longest literal run (>= 3 chars) at paren depth 0 that is not made optional
  /// by a following quantifier and not inside a top-level alternation.
  static String? requiredLiteralOf(String pat) {
    if (pat.contains('|')) {
      var d = 0;
      for (var i = 0; i < pat.length; i++) {
        final c = pat[i];
        if (c == '\\') {
          i++;
        } else if (c == '(') {
          d++;
        } else if (c == ')') {
          d--;
        } else if (c == '|' && d == 0) {
          return null;
        }
      }
    }
    String? best;
    final cur = StringBuffer();
    var depth = 0;
    void flush() {
      final t = cur.toString();
      if (t.length >= 3 && (best == null || t.length > best!.length)) best = t;
      cur.clear();
    }

    for (var i = 0; i < pat.length; i++) {
      final c = pat[i];
      if (c == '\\' && i + 1 < pat.length) {
        final n = pat[i + 1];
        i++;
        if (depth == 0 && '.()[]{}*+?|^\$/-'.contains(n)) {
          final after = i + 1 < pat.length ? pat[i + 1] : '';
          if (after == '?' || after == '*' || after == '{') {
            flush();
          } else {
            cur.write(n);
          }
        } else {
          flush();
        }
      } else if (c == '[' || c == '{') {
        // Character class / counted quantifier: never part of a required literal.
        flush();
        final close = c == '[' ? ']' : '}';
        var j = i + 1;
        while (j < pat.length && pat[j] != close) {
          if (pat[j] == '\\') j++;
          j++;
        }
        i = j;
      } else if (c == '(') {
        flush();
        depth++;
      } else if (c == ')') {
        depth--;
        flush();
      } else if (depth > 0) {
        continue;
      } else if (_litChar.hasMatch(c)) {
        final after = i + 1 < pat.length ? pat[i + 1] : '';
        if (after == '?' || after == '*' || after == '{') {
          flush();
        } else {
          cur.write(c);
        }
      } else {
        flush();
      }
    }
    flush();
    return best;
  }

  static final RegExp _litChar = RegExp(r'[A-Za-z0-9_%,&=<>!]');

  /// All anchor tokens of all token rules, with length/first-char masks so
  /// the hot loops can reject non-vocabulary tokens without hashing.
  final Set<String> _vocab = <String>{};
  int _lenMask = 0; // bit n set: some anchor has length n (n < 62; longer -> bit 62)
  final List<bool> _first = List<bool>.filled(128, false);

  void _buildVocab() {
    for (final a in _anchors) {
      if (a == null) continue;
      for (final t in a) {
        _vocab.add(t);
        _lenMask |= 1 << (t.length < 62 ? t.length : 62);
        final c = t.codeUnitAt(0);
        if (c < 128) _first[c] = true;
      }
    }
  }

  bool _maybeVocab(String s) {
    final n = s.length;
    if (n == 0 || (_lenMask & (1 << (n < 62 ? n : 62))) == 0) return false;
    final c = s.codeUnitAt(0);
    return (c >= 128 || _first[c]) && _vocab.contains(s);
  }

  /// Per token rule: identifiers that must all occur in the source for a match
  /// (null = no usable anchor, always parse).
  final List<List<String>?> _anchors = [];

  static const Set<String> _dropped = {'this', 'final', 'var', 'late'};
  static const Set<String> _canonKinds = {'STR', 'STRI', 'INT', 'DBL'};

  /// Ordered list of pattern tokens that must appear verbatim, in order, in
  /// any matching source. Excludes holes, canonicalised literals, tokens the
  /// normaliser drops, and anything containing quotes, `$` or whitespace.
  static List<String>? _anchorsOf(CompiledPattern c) {
    final out = <String>[];
    for (final t in c.tokens) {
      final x = t.text;
      if (x.isEmpty || _dropped.contains(x) || _canonKinds.contains(x)) continue;
      if (x.contains(RegExp('[\\s\$"\'`]'))) continue;
      out.add(x);
    }
    return out.isEmpty ? null : out;
  }

  /// Cheap pre-filter: false when no active rule can possibly match [source],
  /// so the file need not be parsed. Never a false negative: every token of a
  /// pattern must appear verbatim, and regex rules are run directly.
  bool mayMatch(String source, {Set<String> ignoreRules = const <String>{}, Map<String, String> severities = const <String, String>{}}) {
    for (var i = 0; i < _tokens.length; i++) {
      final e = _tokens[i].$1;
      if (ignoreRules.contains(e.id) || severities[e.id] == 'off') continue;
      final a = _anchors[i];
      if (a == null) return true;
      var pos = 0;
      var ok = true;
      for (final tok in a) {
        final at = source.indexOf(tok, pos);
        if (at < 0) {
          ok = false;
          break;
        }
        pos = at + tok.length;
      }
      if (ok) return true;
    }
    for (final (e, re) in _regex) {
      if (ignoreRules.contains(e.id) || severities[e.id] == 'off') continue;
      if (re.hasMatch(source)) return true;
    }
    return false;
  }

  /// Token-only pre-filter: lexes [source] (no parse) into a lexeme set and
  /// requires every anchor of at least one rule to be present. Sound: the raw
  /// lexeme set is a superset of the canonical token texts used by matching.
  bool mayMatchTokens(String source,
      {Set<String> ignoreRules = const <String>{}, Map<String, String> severities = const <String, String>{}}) {
    final seen = <String>{};
    try {
      lexTokens(source, (offset, length, lexeme) {
        if (length < 62 ? (_lenMask & (1 << length)) != 0 : (_lenMask & (1 << 62)) != 0) {
          final c = source.codeUnitAt(offset);
          if (c >= 128 || _first[c]) {
            final lx = lexeme();
            if (_vocab.contains(lx)) seen.add(lx);
          }
        }
      });
    } on Object {
      return true; // lexer choked (e.g. non-ASCII identifier): let the parser decide
    }
    for (var i = 0; i < _tokens.length; i++) {
      final e = _tokens[i].$1;
      if (ignoreRules.contains(e.id) || severities[e.id] == 'off') continue;
      final a = _anchors[i];
      if (a == null || a.every(seen.contains)) return true;
    }
    for (var i = 0; i < _regex.length; i++) {
      final (e, re) = _regex[i];
      if (ignoreRules.contains(e.id) || severities[e.id] == 'off') continue;
      final lit = _regexLit[i];
      if (lit != null && !source.contains(lit)) continue;
      if (re.hasMatch(source)) return true;
    }
    return false;
  }

  /// True when [anchors] occur in order (strictly increasing token index).
  static bool _orderedPresent(List<String> anchors, Map<String, List<int>> pos) {
    var cur = -1;
    for (final a in anchors) {
      final l = pos[a];
      if (l == null || l.last <= cur) return false;
      var lo = 0, hi = l.length - 1;
      while (lo < hi) {
        final mid = (lo + hi) >> 1;
        if (l[mid] > cur) {
          hi = mid;
        } else {
          lo = mid + 1;
        }
      }
      cur = l[lo];
    }
    return true;
  }

  int get ruleCount => _tokens.length + _regex.length;

  /// Scans one file's [source]; [relPath] is the `/`-separated path stored in
  /// findings. [severities] maps ruleId to info|warning|off.
  List<Finding> scanSource(
    String source,
    String relPath, {
    Map<String, String> severities = const <String, String>{},
    Set<String> ignoreRules = const <String>{},
    double minConfidence = 0.0,
  }) =>
      <Finding>[
        for (final m in scanSourceDetailed(source, relPath,
            severities: severities, ignoreRules: ignoreRules, minConfidence: minConfidence))
          m.finding,
      ];

  /// Like [scanSource] but keeps each finding's rule entry, captures and
  /// receiver (`$1`) range for later type verification.
  List<MatchedFinding> scanSourceDetailed(
    String source,
    String relPath, {
    Map<String, String> severities = const <String, String>{},
    Set<String> ignoreRules = const <String>{},
    double minConfidence = 0.0,
  }) =>
      scanChecked(source, relPath, severities: severities, ignoreRules: ignoreRules, minConfidence: minConfidence)
          .findings;

  /// Never throws: a file that overflows the analyzer, is too large or runs
  /// out of time yields [ScanOutcome.error] (with whatever was found so far).
  ScanOutcome scanChecked(
    String source,
    String relPath, {
    Map<String, String> severities = const <String, String>{},
    Set<String> ignoreRules = const <String>{},
    double minConfidence = 0.0,
  }) {
    if (source.length > maxSourceChars) {
      return ScanOutcome(const <MatchedFinding>[], 'skipped: too large (${source.length} chars, limit $maxSourceChars)');
    }
    if (isGeneratedSource(source)) return ScanOutcome(const <MatchedFinding>[], null);
    final clock = Stopwatch()..start();
    _hasImport = <String, bool>{};
    NormalizedUnit unit;
    try {
      unit = normalizeSource(source, options: const NormalizeOptions(renameLocals: false));
    } on Object catch (e) {
      return ScanOutcome(const <MatchedFinding>[], 'skipped: could not be parsed (${_short(e)})');
    }
    String? error;
    bool overBudget() => clock.elapsed > timeBudget;
    final sup = Suppressions.fromComments(source, unit.commentRanges, (o) => unit.lineInfo.getLocation(o).lineNumber);
    final cands = <_Cand>[];

    try {
      final pos = <String, List<int>>{};
      for (var ti = 0; ti < unit.tokens.length; ti++) {
        final tx = unit.tokens[ti].text;
        if (_maybeVocab(tx)) (pos[tx] ??= <int>[]).add(ti);
      }
      for (var ri = 0; ri < _tokens.length; ri++) {
        final (e, pat) = _tokens[ri];
        if (ignoreRules.contains(e.id) || severities[e.id] == 'off') continue;
        final anc = _anchors[ri];
        if (anc != null && !_orderedPresent(anc, pos)) continue;
        if (overBudget()) {
          error = 'skipped: time budget exceeded (${timeBudget.inSeconds}s), results partial';
          break;
        }
        for (final m in findMatches(unit, pat, guards: e.guards)) {
          final from = unit.tokens[m.start].offset;
          final to = unit.tokens[m.end - 1].end;
          final f = _make(e, source, unit, relPath, from, to, m.captures, m.start, m.end);
          final rs = m.spans['1'];
          int? ro;
          int? rl;
          Range? rr;
          if (rs != null && rs.$2 > rs.$1) {
            ro = unit.tokens[rs.$1].offset;
            rl = unit.tokens[rs.$2 - 1].end - ro;
            rr = _range(unit, ro, ro + rl);
          }
          cands.add(_Cand(f, from, to, MatchedFinding(f, e, m.captures, ro, rl, rr)));
        }
      }
      if (error == null) {
        for (var ri = 0; ri < _regex.length; ri++) {
          final (e, re) = _regex[ri];
          if (ignoreRules.contains(e.id) || severities[e.id] == 'off') continue;
          final lit = _regexLit[ri];
          if (lit != null && !source.contains(lit)) continue;
          if (overBudget()) {
            error = 'skipped: time budget exceeded (${timeBudget.inSeconds}s), results partial';
            break;
          }
          final inStrings = _matchesStringText(e);
          for (final m in re.allMatches(source)) {
            if (unit.inComment(m.start)) continue;
            if (!inStrings && unit.inStringText(m.start)) continue;
            final f = _make(e, source, unit, relPath, m.start, m.end, const {}, -1, -1);
            cands.add(_Cand(f, m.start, m.end, MatchedFinding(f, e, const {}, null, null, null)));
          }
        }
      }
    } on Object catch (e) {
      error = 'partial results: scanning failed (${_short(e)})';
    }

    // Resolve overlapping fixes: keep the most confident (then longest), then
    // earliest. Sort + sweep over the disjoint set of kept fix ranges
    // (binary search), so this is O(n log n) rather than O(n^2).
    cands.sort((a, b) {
      final c = b.f.confidence.compareTo(a.f.confidence);
      if (c != 0) return c;
      final l = (b.to - b.from).compareTo(a.to - a.from);
      if (l != 0) return l;
      final s = a.from.compareTo(b.from);
      return s != 0 ? s : a.f.ruleId.compareTo(b.f.ruleId);
    });
    // A suppressed (inline/file ignore) finding still shadows weaker findings
    // it overlaps: ignoring `isSameDay` must not surface `isSameDayMonth` for
    // the same expression.
    final fixStarts = <int>[];
    final fixEnds = <int>[];
    final seen = <String>{};
    final shown = <_Cand>[];
    final rejected = <_Cand>[];
    for (final c in cands) {
      final f = c.f;
      if (f.confidence < minConfidence) continue;
      final hasFix = f.fix != null && f.fix!.edits.isNotEmpty;
      var at = 0;
      if (hasFix) {
        // First kept fix starting after c.from.
        var lo = 0;
        var hi = fixStarts.length;
        while (lo < hi) {
          final mid = (lo + hi) >> 1;
          if (fixStarts[mid] <= c.from) {
            lo = mid + 1;
          } else {
            hi = mid;
          }
        }
        at = lo;
        if ((lo > 0 && fixEnds[lo - 1] > c.from) || (lo < fixStarts.length && fixStarts[lo] < c.to)) {
          // Lost the overlap: keep it aside so a type check that rejects the winner can retry it.
          if (seen.add('${f.ruleId}|${c.from}|${c.to}') && !sup.isSuppressed(f.ruleId, f.range.startLine)) rejected.add(c);
          continue;
        }
      }
      if (!seen.add('${f.ruleId}|${c.from}|${c.to}')) continue;
      if (hasFix) {
        fixStarts.insert(at, c.from);
        fixEnds.insert(at, c.to);
      }
      if (sup.isSuppressed(f.ruleId, f.range.startLine)) continue;
      shown.add(c);
    }
    shown.sort((a, b) {
      final c = a.f.range.startLine.compareTo(b.f.range.startLine);
      return c != 0 ? c : a.f.range.startCol.compareTo(b.f.range.startCol);
    });
    final out = <MatchedFinding>[];
    for (final c in shown) {
      final sev = severities[c.f.ruleId];
      final mi = c.info;
      if (sev == null) {
        out.add(mi);
      } else {
        final fin = _withSeverity(c.f, sev);
        out.add(MatchedFinding(fin, mi.entry, mi.captures, mi.receiverOffset, mi.receiverLength, mi.receiverRange));
      }
    }
    rejected.sort((a, b) {
      final c = a.f.range.startLine.compareTo(b.f.range.startLine);
      return c != 0 ? c : a.f.range.startCol.compareTo(b.f.range.startCol);
    });
    return ScanOutcome(out, error, syntaxErrors: unit.hasErrors, alternates: <MatchedFinding>[for (final c in rejected) c.info]);
  }

  static String _short(Object e) {
    final t = e.toString().replaceAll(RegExp(r'\s+'), ' ');
    return t.length > 120 ? '${t.substring(0, 117)}...' : t;
  }

  Finding _withSeverity(Finding f, String sev) => Finding(
        kind: f.kind,
        ruleId: f.ruleId,
        file: f.file,
        range: f.range,
        severity: sev,
        message: f.message,
        snippet: f.snippet,
        hash: f.hash,
        fix: f.fix,
        related: f.related,
        confidence: f.confidence,
      );

  Finding _make(
    CatalogEntry e,
    String source,
    NormalizedUnit unit,
    String relPath,
    int from,
    int to,
    Map<String, String> caps,
    int tokStart,
    int tokEnd,
  ) {
    final range = _range(unit, from, to);
    final text = source.substring(from, to);
    final snippet = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    final hash = tokStart >= 0 ? exactHash(unit.tokens, tokStart, tokEnd) : '';
    Fix? fix;
    var message = e.message.isEmpty ? 'Consider ${e.util}.' : e.message;
    if (e.replacement != null && e.replacement!.isNotEmpty) {
      final newText = applyTemplate(e.replacement!, caps);
      if (_syntaxOk(newText)) {
        final needsImport = e.import.isNotEmpty && !(_hasImport[e.import] ??= source.contains(e.import));
        // A hole the pattern repeats (`g().isNotEmpty ? g().last : null`) is evaluated twice by the
        // original code but once by the replacement: only equivalent when it has no side effects.
        var safety = e.safety;
        if (safety == 'safe') {
          for (final h in repeatedHoles(e.pattern)) {
            final t = caps[h] ?? caps['\$$h'];
            if (t != null && mayHaveSideEffects(t)) safety = 'review';
          }
        }
        fix = Fix(
          safety: safety,
          edits: <Edit>[Edit(file: relPath, range: range, newText: newText)],
          addImports: needsImport ? <String>[e.import] : const <String>[],
        );
        message = '$message Replace with `$newText`.';
      } else {
        // Post-condition: a fix whose replaced slice or new text cannot be
        // parsed would corrupt the file; keep the finding, drop the edit.
        message = '$message (No automatic fix: the rewrite would not be valid Dart.)';
      }
    }
    return Finding(
      kind: 'replaceable',
      ruleId: e.id,
      file: relPath,
      range: range,
      severity: e.id.startsWith('deprecated.') ? 'warning' : 'info',
      message: message,
      snippet: snippet.length > 160 ? '${snippet.substring(0, 157)}...' : snippet,
      hash: hash.isEmpty ? exactHashOfText(snippet) : hash,
      fix: fix,
      confidence: e.confidence,
    );
  }

  /// Per scan: whether the source already mentions each rule's import.
  Map<String, bool> _hasImport = <String, bool>{};

  final Map<String, bool> _syntaxCache = <String, bool>{};

  /// True when [text] parses cleanly as statements or as an expression.
  bool _syntaxOk(String text) {
    final hit = _syntaxCache[text];
    if (hit != null) return hit;
    var ok = false;
    for (final wrap in const <String>[
      'void _f() async {\n%\n}',
      'void _f() async {\n_ = (\n%\n);\n}',
      'void _f() async {\n%;\n}',
    ]) {
      if (parseString(content: wrap.replaceFirst('%', text), throwIfDiagnostics: false).errors.isEmpty) {
        ok = true;
        break;
      }
    }
    if (_syntaxCache.length > 5000) _syntaxCache.clear();
    return _syntaxCache[text] = ok;
  }

  Range _range(NormalizedUnit u, int from, int to) {
    final a = u.lineInfo.getLocation(from);
    final b = u.lineInfo.getLocation(to);
    return Range(
      startLine: a.lineNumber,
      startCol: a.columnNumber,
      endLine: b.lineNumber,
      endCol: b.columnNumber,
    );
  }
}

class _Cand {
  _Cand(this.f, this.from, this.to, this.info);
  final Finding f;
  final int from;
  final int to;
  final MatchedFinding info;
}

/// Result of [CatalogMatcher.scanChecked].
class ScanOutcome {
  ScanOutcome(this.findings, this.error, {this.syntaxErrors = false, this.alternates = const <MatchedFinding>[]});
  final List<MatchedFinding> findings;

  /// Candidates that lost the overlap resolution to a kept finding (best first by position).
  /// Used by the type check: when it rejects the winner, an overlapping alternate is retried.
  final List<MatchedFinding> alternates;

  /// Why the file was skipped or only partially scanned (null = complete).
  final String? error;

  /// The file has syntax errors (it was still scanned best-effort).
  final bool syntaxErrors;
}

/// Longest catalog regex accepted.
const int maxCatalogRegexLength = 600;

/// Compiles a catalog regex defensively: null when it is too long, has a
/// quantified group containing a quantifier (`(a+)+`, catastrophic
/// backtracking) or is invalid. Patterns that start with `\w+` are anchored
/// with `(?<!\w)` so a long identifier-character run is scanned once, not
/// once per start offset.
RegExp? compileCatalogRegex(String pattern) {
  if (pattern.length > maxCatalogRegexLength || hasNestedQuantifier(pattern)) return null;
  var p = pattern;
  if (RegExp(r'^\(?\\w[+*]').hasMatch(p)) p = '(?<!\\w)$p';
  try {
    return RegExp(p);
  } on FormatException {
    return null;
  }
}

/// True when some group (or the whole alternation) containing a `+`, `*` or
/// `{n,}` quantifier is itself quantified with `+`, `*` or `{`.
bool hasNestedQuantifier(String pattern) {
  final stack = <bool>[]; // per open group: contains an unbounded quantifier
  var inClass = false;
  for (var i = 0; i < pattern.length; i++) {
    final c = pattern[i];
    if (c == '\\') {
      i++;
      continue;
    }
    if (inClass) {
      if (c == ']') inClass = false;
      continue;
    }
    switch (c) {
      case '[':
        inClass = true;
      case '(':
        stack.add(false);
      case ')':
        if (stack.isEmpty) break;
        final had = stack.removeLast();
        final next = i + 1 < pattern.length ? pattern[i + 1] : '';
        final quantified = next == '+' || next == '*' || (next == '{' && RegExp(r'^\{\d*,\d*\}').hasMatch(pattern.substring(i + 1)));
        if (had && quantified) return true;
        if ((had || quantified) && stack.isNotEmpty) stack[stack.length - 1] = true;
      case '+' || '*':
        if (stack.isNotEmpty) stack[stack.length - 1] = true;
      case '{':
        if (RegExp(r'^\{\d+,\}').hasMatch(pattern.substring(i)) && stack.isNotEmpty) stack[stack.length - 1] = true;
    }
  }
  return false;
}

final RegExp _generatedHeader = RegExp(r'GENERATED CODE');

/// True when a `// ... GENERATED CODE ...` marker appears in the leading
/// lines (first 20), e.g. `// GENERATED CODE - DO NOT MODIFY BY HAND`.
bool isGeneratedSource(String src) {
  var pos = 0;
  for (var line = 0; line < 20 && pos < src.length; line++) {
    var end = src.indexOf('\n', pos);
    if (end < 0) end = src.length;
    final l = src.substring(pos, end).trimLeft();
    if (l.startsWith('//') && _generatedHeader.hasMatch(l)) return true;
    pos = end + 1;
  }
  return false;
}
