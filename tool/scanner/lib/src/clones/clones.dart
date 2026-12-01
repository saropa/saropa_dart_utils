/// Repetition / clone detection ("should be a util"). WS-B public surface.
library;

export 'anti_unifier.dart' show suggestUtil;
export 'block_extractor.dart' show FileUnit, extractFile;
export 'block_normalizer.dart'
    show BlockNormalizer, DefaultBlockNormalizer, NormToken;
export 'clone_detector.dart' show CloneDetector, assignRankIds;
export 'clone_models.dart';
export 'clone_runner.dart'
    show CloneRunner, CloneRunStats, globToRegExp, defaultCloneExcludes;
export 'finding_builder.dart' show buildFindings;
export 'noise/noise.dart';
export 'hashing.dart' show winnow, hashSlice, sliceTokens;
export 'similarity/abstraction.dart' show Abstraction;
export 'similarity/explain.dart' show PairExplanation, DiffOp, explainBlocks;
export 'similarity/graph.dart'
    show
        SimilarityGraph,
        GraphNode,
        GraphEdge,
        SweepRow,
        clustersFromGraph,
        sweepGraph,
        formatSweep;
export 'similarity/lcs.dart' show Alignment, align, lcsLength;
export 'similarity/options.dart' show CloneOptions;
export 'similarity/stable_ids.dart' show ClusterRegistry, assignStableIds;
export 'similarity/subsume.dart' show subsumeClusters, IntervalTree;
export 'similarity/interest.dart' show interestOf, interestOfBlock;
