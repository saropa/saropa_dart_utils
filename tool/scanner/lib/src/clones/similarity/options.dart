/// User-facing clone-detection knobs and the four presets (plan 03 section 4).
library;

import 'dart:math' as math;

/// Flat, resolved option set. Build with [CloneOptions.preset] and override
/// individual knobs via `copyWith`; [CloneOptions.legacy] reproduces the
/// historical `CloneRunner.run` defaults.
class CloneOptions {
  const CloneOptions({
    this.preset = 'custom',
    this.similarity = 0.85,
    this.minTokens = 0,
    this.minStatements = 6,
    this.minOccurrencesLarge = 2,
    this.minOccurrencesSmall = 3,
    this.largeBlockStatements = 8,
    this.largeBlockTokens = 60,
    this.maxGap = 40,
    this.maxStmtGap = 3,
    this.level = 2,
    this.ignoreLiterals = true,
    this.ignoreIdentifiers = false,
    this.ignoreTypes = false,
    this.callOrderSignificant = true,
    this.crossFileOnly = false,
    this.includeTests = true,
    this.excludeBoilerplate = false,
    this.explainRatio = 0.8,
    this.explainSlack = 0.25,
    this.minInterest = 0.0,
    this.sizeCoefficient = 3.0,
    this.chanceMargin = 0.25,
    this.noiseFilters = true,
    this.excludeGenerated = true,
    this.excludeLowPriority = true,
    this.excludeDataTables = true,
    this.dataLiteralRatio = 0.6,
    this.excludeDeclarative = true,
    this.declarativeRatio = 0.55,
    this.declarativeMinStatements = 15,
    this.minExpressionTokens = 60,
    this.hugeClusterMembers = 25,
    this.hugeClusterMaxTokens = 40,
    this.singleFileMinTokens = 100,
  });

  /// Preset name this option set started from ("custom" when none).
  final String preset;

  /// Base similarity S (token-LCS ratio, 0..1).
  final double similarity;

  /// Fuzzy (non-exact) matches below this many tokens are ignored.
  final int minTokens;
  final int minStatements;

  /// Occurrences needed to report a SUBSTANTIAL block (>= [largeBlockStatements]
  /// meaningful statements or >= [largeBlockTokens] tokens): two copies of a
  /// big block are already worth extracting.
  final int minOccurrencesLarge;

  /// Occurrences needed to report a SMALL block (small repeats are idioms
  /// unless they recur).
  final int minOccurrencesSmall;
  final int largeBlockStatements;
  final int largeBlockTokens;

  /// Back-compat alias: the stricter (small-block) requirement.
  int get minOccurrences => minOccurrencesSmall;

  /// Smallest occurrence count any block can need (candidate pre-filters).
  int get minOccurrencesFloor => minOccurrencesLarge < minOccurrencesSmall
      ? minOccurrencesLarge
      : minOccurrencesSmall;

  /// True when a block of [statements] statements / [tokens] tokens is substantial.
  bool isLargeBlock(int statements, int tokens) =>
      statements >= largeBlockStatements || tokens >= largeBlockTokens;

  /// Occurrences required for a block of this size.
  int requiredOccurrences(int statements, int tokens) =>
      isLargeBlock(statements, tokens)
          ? minOccurrencesLarge
          : minOccurrencesSmall;

  /// Longest contiguous inserted/deleted token run an edge may contain.
  final int maxGap;

  /// Statement-level gap tolerated while extending a statement run.
  final int maxStmtGap;

  /// Abstraction level: 1 alpha-renamed locals, 2 + locals/free ids collapsed,
  /// 3 + all identifier names collapsed.
  final int level;
  final bool ignoreLiterals;
  final bool ignoreIdentifiers;
  final bool ignoreTypes;
  final bool callOrderSignificant;
  final bool crossFileOnly;
  final bool includeTests;
  final bool excludeBoilerplate;

  /// Parent-explains-child subsumption (plan 01 section 4.3).
  final double explainRatio;
  final double explainSlack;

  /// Clusters whose mean interestingness is below this are dropped.
  final double minInterest;

  /// `c` in `S_eff(n) = S + (1-S) * c / sqrt(n)`.
  final double sizeCoefficient;

  /// Largest allowed gap between token similarity and statement-level
  /// similarity of a fuzzy pair (0 disables the cross-check).
  final double chanceMargin;

  // ---- noise filters (see lib/src/clones/noise/) --------------------------

  /// Master switch for every noise filter below (`--no-noise-filter`).
  final bool noiseFilters;

  /// Drop generated files (header comment / well-known generator suffixes).
  final bool excludeGenerated;

  /// Drop test, example, fixture, docs and translation paths unless the caller
  /// asks for them (`--low-priority normal` maps to `false`).
  final bool excludeLowPriority;

  /// Drop files and clusters dominated by literals (translations, data tables).
  final bool excludeDataTables;

  /// Share of literal tokens (of all non-punctuation tokens) above which a
  /// file or block counts as a data table.
  final double dataLiteralRatio;

  /// Drop declaration-only shapes: nested constructor-call (widget) trees,
  /// const-heavy builders and enum-like bodies without real logic.
  final bool excludeDeclarative;

  /// Share of constructor-call / named-argument / literal tokens above which a
  /// block is declaration-shaped.
  final double declarativeRatio;

  /// A declaration-shaped block is still kept when it has at least this many
  /// statements (a long block is real code even when it is mostly calls).
  final int declarativeMinStatements;

  /// Expression-level clusters whose members average fewer tokens are dropped.
  final int minExpressionTokens;

  /// A cluster with at least this many members whose average size is below
  /// [hugeClusterMaxTokens] is boilerplate (generated-looking repetition).
  final int hugeClusterMembers;
  final int hugeClusterMaxTokens;

  /// Clusters confined to ONE file whose members average fewer tokens than
  /// this are local idioms (unrolled rounds, style constants), not extractable
  /// shared code. 0 disables.
  final int singleFileMinTokens;

  /// Part of [buildKey]: the file-level filters change which blocks enter the
  /// graph.
  String get noiseKey => noiseFilters
      ? 'nz${excludeGenerated ? 1 : 0}${excludeLowPriority ? 1 : 0}'
          '${excludeDataTables ? 1 : 0}_${dataLiteralRatio.toStringAsFixed(2)}'
      : 'nz0';

  static const List<String> presetNames = <String>[
    'strict',
    'balanced',
    'loose',
    'exploratory',
  ];

  /// The historical defaults of `CloneRunner.run` (no preset).
  factory CloneOptions.legacy({
    int minStatements = 6,
    int minOccurrences = 3,
    double similarity = 0.85,
  }) =>
      CloneOptions(
        minStatements: minStatements,
        minOccurrencesLarge: minOccurrences,
        minOccurrencesSmall: minOccurrences,
        similarity: similarity,
      );

  /// The product defaults (no preset): 2 occurrences for substantial blocks
  /// (>= 8 statements or >= 60 tokens), 3 for small ones.
  factory CloneOptions.defaults() => const CloneOptions();

  /// One of [presetNames]; throws [ArgumentError] otherwise.
  factory CloneOptions.preset(String name) {
    switch (name) {
      case 'strict':
        return const CloneOptions(
          preset: 'strict',
          similarity: 0.95,
          minTokens: 60,
          minStatements: 6,
          minOccurrencesLarge: 3,
          minOccurrencesSmall: 3,
          maxGap: 2,
          maxStmtGap: 1,
          level: 1,
          ignoreLiterals: false,
          crossFileOnly: true,
          includeTests: false,
          excludeBoilerplate: true,
          minInterest: 0.25,
        );
      case 'balanced':
        return const CloneOptions(
          preset: 'balanced',
          similarity: 0.85,
          minTokens: 40,
          minStatements: 5,
          minOccurrencesLarge: 2,
          minOccurrencesSmall: 3,
          maxGap: 8,
          maxStmtGap: 2,
          level: 2,
          includeTests: false,
          excludeBoilerplate: true,
          minInterest: 0.15,
        );
      case 'loose':
        return const CloneOptions(
          preset: 'loose',
          similarity: 0.75,
          minTokens: 30,
          minStatements: 4,
          minOccurrencesLarge: 2,
          minOccurrencesSmall: 2,
          maxGap: 20,
          maxStmtGap: 3,
          level: 3,
          ignoreIdentifiers: true,
          ignoreTypes: true,
          callOrderSignificant: false,
          includeTests: true,
          excludeBoilerplate: true,
          minInterest: 0.1,
        );
      case 'exploratory':
        return const CloneOptions(
          preset: 'exploratory',
          similarity: 0.60,
          minTokens: 20,
          minStatements: 3,
          minOccurrencesLarge: 2,
          minOccurrencesSmall: 2,
          maxGap: 40,
          maxStmtGap: 4,
          level: 3,
          ignoreIdentifiers: true,
          ignoreTypes: true,
          callOrderSignificant: false,
          includeTests: true,
          excludeBoilerplate: false,
        );
    }
    throw ArgumentError.value(
      name,
      'preset',
      'expected one of ${presetNames.join(', ')}',
    );
  }

  /// Effective abstraction level (ignoring identifiers implies level 3).
  int get effectiveLevel => ignoreIdentifiers ? 3 : level;

  /// `S_eff(n)`: the stricter threshold applied to blocks of [n] tokens.
  double effectiveSimilarity(int n, [double? s]) =>
      effectiveFor(s ?? similarity, n, sizeCoefficient);

  static double effectiveFor(double s, int n, double c) {
    if (n <= 0) return s;
    return math.min(0.99, s + (1 - s) * c / math.sqrt(n));
  }

  CloneOptions copyWith({
    String? preset,
    double? similarity,
    int? minTokens,
    int? minStatements,
    int? minOccurrences,
    int? minOccurrencesLarge,
    int? minOccurrencesSmall,
    int? largeBlockStatements,
    int? largeBlockTokens,
    int? maxGap,
    int? maxStmtGap,
    int? level,
    bool? ignoreLiterals,
    bool? ignoreIdentifiers,
    bool? ignoreTypes,
    bool? callOrderSignificant,
    bool? crossFileOnly,
    bool? includeTests,
    bool? excludeBoilerplate,
    double? explainRatio,
    double? explainSlack,
    double? minInterest,
    double? sizeCoefficient,
    double? chanceMargin,
    bool? noiseFilters,
    bool? excludeGenerated,
    bool? excludeLowPriority,
    bool? excludeDataTables,
    double? dataLiteralRatio,
    bool? excludeDeclarative,
    double? declarativeRatio,
    int? declarativeMinStatements,
    int? minExpressionTokens,
    int? hugeClusterMembers,
    int? hugeClusterMaxTokens,
    int? singleFileMinTokens,
  }) =>
      CloneOptions(
        preset: preset ?? this.preset,
        similarity: similarity ?? this.similarity,
        minTokens: minTokens ?? this.minTokens,
        minStatements: minStatements ?? this.minStatements,
        // `minOccurrences` sets both tiers (an explicit uniform requirement).
        minOccurrencesLarge:
            minOccurrencesLarge ?? minOccurrences ?? this.minOccurrencesLarge,
        minOccurrencesSmall:
            minOccurrencesSmall ?? minOccurrences ?? this.minOccurrencesSmall,
        largeBlockStatements: largeBlockStatements ?? this.largeBlockStatements,
        largeBlockTokens: largeBlockTokens ?? this.largeBlockTokens,
        maxGap: maxGap ?? this.maxGap,
        maxStmtGap: maxStmtGap ?? this.maxStmtGap,
        level: level ?? this.level,
        ignoreLiterals: ignoreLiterals ?? this.ignoreLiterals,
        ignoreIdentifiers: ignoreIdentifiers ?? this.ignoreIdentifiers,
        ignoreTypes: ignoreTypes ?? this.ignoreTypes,
        callOrderSignificant: callOrderSignificant ?? this.callOrderSignificant,
        crossFileOnly: crossFileOnly ?? this.crossFileOnly,
        includeTests: includeTests ?? this.includeTests,
        excludeBoilerplate: excludeBoilerplate ?? this.excludeBoilerplate,
        explainRatio: explainRatio ?? this.explainRatio,
        explainSlack: explainSlack ?? this.explainSlack,
        minInterest: minInterest ?? this.minInterest,
        sizeCoefficient: sizeCoefficient ?? this.sizeCoefficient,
        chanceMargin: chanceMargin ?? this.chanceMargin,
        noiseFilters: noiseFilters ?? this.noiseFilters,
        excludeGenerated: excludeGenerated ?? this.excludeGenerated,
        excludeLowPriority: excludeLowPriority ?? this.excludeLowPriority,
        excludeDataTables: excludeDataTables ?? this.excludeDataTables,
        dataLiteralRatio: dataLiteralRatio ?? this.dataLiteralRatio,
        excludeDeclarative: excludeDeclarative ?? this.excludeDeclarative,
        declarativeRatio: declarativeRatio ?? this.declarativeRatio,
        declarativeMinStatements:
            declarativeMinStatements ?? this.declarativeMinStatements,
        minExpressionTokens: minExpressionTokens ?? this.minExpressionTokens,
        hugeClusterMembers: hugeClusterMembers ?? this.hugeClusterMembers,
        hugeClusterMaxTokens: hugeClusterMaxTokens ?? this.hugeClusterMaxTokens,
        singleFileMinTokens: singleFileMinTokens ?? this.singleFileMinTokens,
      );

  /// Knobs that decide which pairs enter the persisted graph; a stored graph
  /// is reusable only when this string matches and its floor is low enough.
  String get buildKey =>
      'ms$minStatements|l$effectiveLevel|lit${ignoreLiterals ? 1 : 0}|'
      'id${ignoreIdentifiers ? 1 : 0}|co${callOrderSignificant ? 1 : 0}|'
      'sg$maxStmtGap|$noiseKey';

  /// Short label like `balanced +2` (preset plus number of overrides).
  String describe() {
    if (preset == 'custom') return 'custom';
    final base = CloneOptions.preset(preset);
    var n = 0;
    if (similarity != base.similarity) n++;
    if (minTokens != base.minTokens) n++;
    if (minStatements != base.minStatements) n++;
    if (minOccurrencesLarge != base.minOccurrencesLarge) n++;
    if (minOccurrencesSmall != base.minOccurrencesSmall) n++;
    if (largeBlockStatements != base.largeBlockStatements ||
        largeBlockTokens != base.largeBlockTokens) n++;
    if (maxGap != base.maxGap) n++;
    if (level != base.level) n++;
    if (ignoreLiterals != base.ignoreLiterals) n++;
    if (ignoreIdentifiers != base.ignoreIdentifiers) n++;
    if (crossFileOnly != base.crossFileOnly) n++;
    if (includeTests != base.includeTests) n++;
    if (noiseFilters != base.noiseFilters) n++;
    return n == 0 ? preset : '$preset +$n';
  }
}
