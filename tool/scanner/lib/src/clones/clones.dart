/// Repetition / clone detection ("should be a util"). WS-B public surface.
library;

export 'anti_unifier.dart' show suggestUtil;
export 'block_extractor.dart' show FileUnit, extractFile;
export 'block_normalizer.dart'
    show BlockNormalizer, DefaultBlockNormalizer, NormToken;
export 'clone_detector.dart' show CloneDetector;
export 'clone_models.dart';
export 'clone_runner.dart'
    show CloneRunner, CloneRunStats, globToRegExp, defaultCloneExcludes;
export 'finding_builder.dart' show buildFindings;
export 'hashing.dart' show winnow, hashSlice, sliceTokens;
