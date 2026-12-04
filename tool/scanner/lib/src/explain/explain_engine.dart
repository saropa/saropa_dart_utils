/// `explain <file>:<line>` : why was this location flagged?
library;

import '../catalog/catalog.dart';
import '../match/matcher.dart';
import '../match/suppress.dart';
import '../match/token_matcher.dart';
import '../models.dart';
import '../normalize/normalize.dart';

/// One step of the explanation, rendered as a line by CLI / webview.
class ExplainStep {
  const ExplainStep(this.stage, this.text);

  /// normalise | match | holes | guard | confidence | safety | verify.
  final String stage;
  final String text;

  Map<String, dynamic> toJson() => {'stage': stage, 'text': text};
  @override
  String toString() => '[$stage] $text';
}

/// A rule that matched at the requested line.
class RuleExplanation {
  RuleExplanation({
    required this.entry,
    required this.tokenStart,
    required this.tokenEnd,
    required this.tokens,
    required this.holes,
    required this.survived,
    required this.steps,
  });

  final CatalogEntry entry;
  final int tokenStart;
  final int tokenEnd;

  /// Canonical token texts of the matched span.
  final List<String> tokens;

  /// Hole name -> bound source text.
  final Map<String, String> holes;

  /// False when the match existed but a later stage dropped it.
  final bool survived;
  final List<ExplainStep> steps;
}

/// Result of [explainAt].
class Explanation {
  Explanation(this.file, this.line, this.lineTokens, this.rules);
  final String file;
  final int line;

  /// Normalised tokens that start on [line] (what the matcher actually saw).
  final List<String> lineTokens;
  final List<RuleExplanation> rules;

  bool get flagged => rules.any((r) => r.survived);

  String render() {
    final b = StringBuffer(
      '$file:$line\n  normalised: ${lineTokens.join(' ')}\n',
    );
    if (rules.isEmpty)
      b.writeln('  no rule matches here (try: why-not <rule> $file:$line)');
    for (final r in rules) {
      b.writeln('  rule ${r.entry.id}${r.survived ? '' : ' (DROPPED)'}');
      // State the rule's reason before the mechanics of how it matched.
      if (r.entry.why.isNotEmpty) b.writeln('    why: ${r.entry.why}');
      for (final s in r.steps) {
        b.writeln('    $s');
      }
    }
    return b.toString();
  }
}

/// Replays catalog matching for [source] and explains every rule whose match
/// covers 1-based [line]. Uses only public APIs: [normalizeSource],
/// [findMatches], [CatalogMatcher.scanSource], [Suppressions].
Explanation explainAt(
  String source,
  String relPath,
  int line,
  List<CatalogEntry> catalog, {
  Map<String, String> severities = const {},
  Set<String> ignoreRules = const {},
  double minConfidence = 0.0,
}) {
  final unit = normalizeSource(
    source,
    options: const NormalizeOptions(renameLocals: false),
  );
  final sup = Suppressions.fromComments(
    source,
    unit.commentRanges,
    (o) => unit.lineInfo.getLocation(o).lineNumber,
  );
  final survivors = CatalogMatcher(catalog).scanSource(
    source,
    relPath,
    severities: severities,
    ignoreRules: ignoreRules,
    minConfidence: minConfidence,
  );
  final lineToks = <String>[
    for (final t in unit.tokens)
      if (unit.lineInfo.getLocation(t.offset).lineNumber == line) t.text,
  ];
  final out = <RuleExplanation>[];
  for (final e in catalog) {
    if (!e.isMatchable || e.matcher != 'tokens') continue;
    final pat = CompiledPattern.compile(e.pattern);
    if (pat == null) continue;
    for (final m in findMatches(unit, pat, guards: e.guards)) {
      final s =
          unit.lineInfo.getLocation(unit.tokens[m.start].offset).lineNumber;
      final en =
          unit.lineInfo.getLocation(unit.tokens[m.end - 1].end).lineNumber;
      if (line < s || line > en) continue;
      out.add(
        _explainOne(
          e,
          pat,
          unit,
          m,
          s,
          sup,
          survivors,
          severities,
          ignoreRules,
          minConfidence,
          relPath,
        ),
      );
    }
  }
  return Explanation(relPath, line, lineToks, out);
}

RuleExplanation _explainOne(
  CatalogEntry e,
  CompiledPattern pat,
  NormalizedUnit unit,
  TokenMatch m,
  int startLine,
  Suppressions sup,
  List<Finding> survivors,
  Map<String, String> sev,
  Set<String> ignore,
  double minConf,
  String relPath,
) {
  final steps = <ExplainStep>[];
  final toks = [for (var i = m.start; i < m.end; i++) unit.tokens[i].text];
  steps.add(
    ExplainStep('normalise', 'tokens ${m.start}..${m.end}: ${toks.join(' ')}'),
  );
  steps.add(
    ExplainStep(
      'match',
      'pattern `${e.pattern}` (${pat.tokens.length} tokens, matcher ${e.matcher})',
    ),
  );
  final holes = Map<String, String>.of(m.captures);
  for (final k in holes.keys.toList()..sort()) {
    steps.add(ExplainStep('holes', '\$$k = `${holes[k]}`'));
  }
  var dropped = false;
  // Guards, in the order scanSource applies them.
  if (ignore.contains(e.id)) {
    steps.add(const ExplainStep('guard', 'FAIL rule listed in ignoreRules'));
    dropped = true;
  }
  if (sev[e.id] == 'off') {
    steps.add(const ExplainStep('guard', 'FAIL severity override is off'));
    dropped = true;
  }
  if (e.confidence < minConf) {
    steps.add(
      ExplainStep(
        'guard',
        'FAIL confidence ${e.confidence} < minConfidence $minConf',
      ),
    );
    dropped = true;
  }
  if (sup.isSuppressed(e.id, startLine)) {
    steps.add(
      const ExplainStep('guard', 'FAIL suppressed by // saropa_scan:ignore'),
    );
    dropped = true;
  }
  steps.add(
    ExplainStep(
      'guard',
      'boundary ok (findMatches accepted token before/after)',
    ),
  );
  steps.add(
    ExplainStep(
      'confidence',
      '${e.confidence} = catalog value (no runtime adjustment recorded; see 14_explainability.md Gap 1)',
    ),
  );
  steps.add(
    ExplainStep(
      'safety',
      'tier ${e.safety} = catalog value; import ${e.import.isEmpty ? '(none)' : e.import}',
    ),
  );
  final survived = !dropped &&
      survivors.any((f) => f.ruleId == e.id && f.range.startLine == startLine);
  if (!dropped && !survived) {
    steps.add(
      const ExplainStep(
        'guard',
        'FAIL lost overlap resolution to a higher-confidence / longer fix',
      ),
    );
  }
  return RuleExplanation(
    entry: e,
    tokenStart: m.start,
    tokenEnd: m.end,
    tokens: toks,
    holes: holes,
    survived: survived,
    steps: steps,
  );
}
