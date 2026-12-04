/// Library clone matching: flags project code that copies a saropa_dart_utils
/// implementation and derives the exact replacing call. See WIRING.md.
library;

export 'call_builder.dart' show BoundHole, CallPlan, planCall;
export 'lib_matcher.dart'
    show
        FileMatchResult,
        LibFinding,
        LibMatchStats,
        LibMatcher,
        LibReject,
        MatchTier,
        // Reason text of library-copy findings (tested; reused by tooling).
        libMatchWhy;
export 'merge.dart' show MergeResult, deriveCatalogEntries, mergeWithCatalog;
export 'options.dart';
export 'project_unit.dart' show WinKind;
export 'roundtrip.dart' show ProofResult, proveInline;
export 'runner.dart'
    show LibMatchRun, LibMatchRunner, isFlutterProject, isUtilPackage;
export 'unifier.dart';
export 'util_index.dart'
    show
        LibIndexLoad,
        UtilIndex,
        installedUtilsLib,
        loadLibIndex,
        prebuiltIndexName,
        writeLibIndexFile;
export 'util_index_builder.dart'
    show LibIndexBuilder, LibIndexData, hashLibDir, libIndexVersion;
export 'util_model.dart' show UtilKind, UtilMember, UtilParam;
