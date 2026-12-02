/// Tunable thresholds for library clone matching.
library;

/// Named bundles of thresholds (see plans/scanner/dupes/03_fuzzy_tuning.md).
enum LibMatchPreset { strict, balanced, loose }

/// Where libmatch takes its candidate regions from (binding, effect checks,
/// round-trip proof and emission are identical for every mode).
///   kgram  anchor k-gram voting (the original retrieval)
///   ulf    ULF structural hash lookup (alpha/literal-abstracted, see plans/scanner/unified/07_ulf_benchmark.md)
///   both   union of the two
enum CandidateMode { kgram, ulf, both }

class LibMatchOptions {
  const LibMatchOptions({
    this.similarity = 0.85,
    this.sizeC = 1.0,
    this.minBodyTokens = 12,
    this.minLiteralTokens = 20,
    this.minNearTokens = 32,
    this.minMatchedTokens = 20,
    this.maxDiffRuns = 4,
    this.gramK = 4,
    this.anchorHitRatio = 0.55,
    this.maxPosting = 40,
    this.maxRunStatements = 10,
    this.includeUnproven = false,
    this.nearMinSimilarity = 0.95,
    this.includeDiverges = true,
    this.includeLiteralChanged = true,
    this.allowFlutter = false,
    this.allowDeprecated = false,
    this.proveSafe = true,
    this.candidates = CandidateMode.both,
    this.ulfLevels = 2,
  });

  factory LibMatchOptions.preset(LibMatchPreset p) => switch (p) {
        LibMatchPreset.strict => const LibMatchOptions(
            similarity: 0.95,
            minBodyTokens: 16,
            minLiteralTokens: 30,
            minNearTokens: 48,
            minMatchedTokens: 36,
            maxDiffRuns: 2,
          ),
        LibMatchPreset.balanced => const LibMatchOptions(),
        LibMatchPreset.loose => const LibMatchOptions(
            similarity: 0.75,
            minBodyTokens: 10,
            minLiteralTokens: 14,
            minNearTokens: 20,
            minMatchedTokens: 12,
            maxDiffRuns: 6,
            anchorHitRatio: 0.45,
            nearMinSimilarity: 0,
          ),
      };

  /// Minimum token-LCS ratio for a near-miss (before the size correction).
  final double similarity;

  /// `c` of `S + (1 - S) * c / sqrt(n)`.
  final double sizeC;

  /// Util bodies shorter than this many canonical tokens are never matched
  /// (the hand-written catalog covers idioms of that size).
  final int minBodyTokens;
  final int minLiteralTokens;
  final int minNearTokens;
  final int minMatchedTokens;
  final int maxDiffRuns;
  final int gramK;

  /// Fraction of a util's anchor k-grams that must occur in a region.
  final double anchorHitRatio;
  final int maxPosting;
  final int maxRunStatements;

  /// Also report exact matches whose round-trip proof was inconclusive.
  final bool includeUnproven;

  /// Near copies (`.diverges`) below this similarity are marked hidden in the default view
  /// (the near tier is ~10% precise on real code). `--include-unproven` and `--preset loose` show all.
  /// A reporting filter only: it never changes what is matched, so benchmarks that read the
  /// hidden list see the same findings.
  final double nearMinSimilarity;

  /// Whether a finding of [tier] / [similarity] is shown in the default view.
  bool showsNear(double sim) => includeUnproven || sim >= nearMinSimilarity;

  /// Report near-misses (`lib.<...>.diverges`).
  final bool includeDiverges;

  /// Report copies that differ only in literals (review tier).
  final bool includeLiteralChanged;

  /// Suggest Flutter-dependent utils (false for pure-Dart projects).
  final bool allowFlutter;
  final bool allowDeprecated;

  /// Run the inline round-trip check (needed for the `safe` tier).
  final bool proveSafe;

  /// Candidate provider (see [CandidateMode]).
  final CandidateMode candidates;

  /// Highest ULF level used for candidates (1 alpha, 2 +literals, 3 shape).
  final int ulfLevels;

  LibMatchOptions copyWith({
    double? similarity,
    bool? includeUnproven,
    double? nearMinSimilarity,
    bool? allowFlutter,
    CandidateMode? candidates,
    int? ulfLevels,
    bool? includeDiverges,
    bool? includeLiteralChanged,
  }) =>
      LibMatchOptions(
        similarity: similarity ?? this.similarity,
        sizeC: sizeC,
        minBodyTokens: minBodyTokens,
        minLiteralTokens: minLiteralTokens,
        minNearTokens: minNearTokens,
        minMatchedTokens: minMatchedTokens,
        maxDiffRuns: maxDiffRuns,
        gramK: gramK,
        anchorHitRatio: anchorHitRatio,
        maxPosting: maxPosting,
        maxRunStatements: maxRunStatements,
        includeUnproven: includeUnproven ?? this.includeUnproven,
        nearMinSimilarity: nearMinSimilarity ?? this.nearMinSimilarity,
        includeDiverges: includeDiverges ?? this.includeDiverges,
        includeLiteralChanged:
            includeLiteralChanged ?? this.includeLiteralChanged,
        allowFlutter: allowFlutter ?? this.allowFlutter,
        allowDeprecated: allowDeprecated,
        proveSafe: proveSafe,
        candidates: candidates ?? this.candidates,
        ulfLevels: ulfLevels ?? this.ulfLevels,
      );

  /// Part of the per-file cache key.
  String get cacheKey =>
      '$similarity|$sizeC|$minBodyTokens|$minLiteralTokens|$minNearTokens|$minMatchedTokens|$maxDiffRuns|$gramK|$anchorHitRatio|'
      '$maxPosting|$maxRunStatements|$includeUnproven|$includeDiverges|$includeLiteralChanged|$allowFlutter|'
      '$allowDeprecated|$proveSafe|${candidates.name}|$ulfLevels';
}
