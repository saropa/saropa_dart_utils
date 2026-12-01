/// Matches project source against the catalog and produces [Finding]s.
library;

import '../catalog/catalog.dart';
import '../hash/hash.dart';
import '../models.dart';
import '../normalize/normalize.dart';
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
        try {
          _regex.add((e, RegExp(e.pattern)));
        } on FormatException {
          // Bad pattern in a user catalog: skip it.
        }
      }
    }
  }

  final List<(CatalogEntry, CompiledPattern)> _tokens = [];
  final List<(CatalogEntry, RegExp)> _regex = [];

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
  }) {
    final unit = normalizeSource(source, options: const NormalizeOptions(renameLocals: false));
    final sup = Suppressions.parse(source);
    final cands = <Finding>[];
    final info = <Finding, MatchedFinding>{};

    for (final (e, pat) in _tokens) {
      if (ignoreRules.contains(e.id) || severities[e.id] == 'off') continue;
      for (final m in findMatches(unit, pat, guards: e.guards)) {
        final from = unit.tokens[m.start].offset;
        final to = unit.tokens[m.end - 1].end;
        final f = _make(e, source, unit, relPath, from, to, m.captures, m.start, m.end);
        cands.add(f);
        final rs = m.spans['1'];
        int? ro;
        int? rl;
        Range? rr;
        if (rs != null && rs.$2 > rs.$1) {
          ro = unit.tokens[rs.$1].offset;
          rl = unit.tokens[rs.$2 - 1].end - ro;
          rr = _range(unit, ro, ro + rl);
        }
        info[f] = MatchedFinding(f, e, m.captures, ro, rl, rr);
      }
    }
    for (final (e, re) in _regex) {
      if (ignoreRules.contains(e.id) || severities[e.id] == 'off') continue;
      for (final m in re.allMatches(source)) {
        if (_inComment(source, m.start)) continue;
        final f = _make(e, source, unit, relPath, m.start, m.end, const {}, -1, -1);
        cands.add(f);
        info[f] = MatchedFinding(f, e, const {}, null, null, null);
      }
    }

    // Resolve overlapping fixes: keep the most confident (then longest).
    cands.sort((a, b) {
      final c = b.confidence.compareTo(a.confidence);
      if (c != 0) return c;
      return _len(b).compareTo(_len(a));
    });
    // A suppressed (inline/file ignore) finding still shadows weaker findings
    // it overlaps: ignoring `isSameDay` must not surface `isSameDayMonth` for
    // the same expression.
    final kept = <Finding>[];
    final shown = <Finding>[];
    for (final f in cands) {
      if (f.confidence < minConfidence) continue;
      final sev = severities[f.ruleId];
      final fin = sev == null ? f : _withSeverity(f, sev);
      final hasFix = f.fix != null && f.fix!.edits.isNotEmpty;
      if (hasFix) {
        if (kept.any((k) => k.fix != null && k.fix!.edits.isNotEmpty && k.range.overlaps(f.range))) {
          continue;
        }
      }
      if (kept.any((k) => k.ruleId == f.ruleId && k.range == f.range)) continue;
      kept.add(f);
      if (sup.isSuppressed(f.ruleId, f.range.startLine)) continue;
      shown.add(fin);
      final mi = info[f];
      if (mi != null) info[fin] = MatchedFinding(fin, mi.entry, mi.captures, mi.receiverOffset, mi.receiverLength, mi.receiverRange);
    }
    shown.sort((a, b) {
      final c = a.range.startLine.compareTo(b.range.startLine);
      return c != 0 ? c : a.range.startCol.compareTo(b.range.startCol);
    });
    return <MatchedFinding>[for (final f in shown) info[f]!];
  }

  int _len(Finding f) => (f.range.endLine - f.range.startLine) * 1000 + f.range.endCol - f.range.startCol;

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

  bool _inComment(String s, int off) {
    final ls = s.lastIndexOf('\n', off == 0 ? 0 : off - 1) + 1;
    final prefix = s.substring(ls, off);
    return RegExp(r'^\s*//').hasMatch(prefix) || prefix.contains('// ');
  }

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
      final needsImport = e.import.isNotEmpty && !source.contains(e.import);
      fix = Fix(
        safety: e.safety,
        edits: <Edit>[Edit(file: relPath, range: range, newText: newText)],
        addImports: needsImport ? <String>[e.import] : const <String>[],
      );
      message = '$message Replace with `$newText`.';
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
