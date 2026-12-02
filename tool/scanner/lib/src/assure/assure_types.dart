/// Types for the 1-for-1 assurance ladder (plans/scanner/dupes/04_one_for_one.md).
library;

/// Assurance label, ordered weakest to strongest so `min` by index is the
/// honest merge.
enum AssuranceLabel {
  unsafe,
  review,
  tested,
  verified,
  proven;

  String get text => name.toUpperCase();

  /// Mapping onto the existing `fix.safety` values.
  String get safety => switch (this) {
        AssuranceLabel.proven || AssuranceLabel.verified => 'safe',
        AssuranceLabel.tested || AssuranceLabel.review => 'review',
        AssuranceLabel.unsafe => 'unsafe',
      };

  static AssuranceLabel min(AssuranceLabel a, AssuranceLabel b) =>
      a.index <= b.index ? a : b;
}

/// Outcome of one layer.
enum LayerStatus { passed, failed, inconclusive, skipped }

/// Result of a single layer. [cap] is the highest label this layer allows;
/// a skipped layer never raises anything and states why.
class LayerResult {
  const LayerResult({
    required this.layer,
    required this.status,
    required this.cap,
    required this.reason,
    this.details = const <String>[],
  });

  /// `L1`..`L5`.
  final String layer;
  final LayerStatus status;
  final AssuranceLabel cap;
  final String reason;
  final List<String> details;

  bool get ran => status != LayerStatus.skipped;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'layer': layer,
        'status': status.name,
        'ran': ran,
        'cap': cap.text,
        'reason': reason,
        if (details.isNotEmpty) 'details': details,
      };
}

/// Severity of a hazard; maps to the cap it imposes.
enum HazardSeverity {
  /// Harmless remark (e.g. extra stack frame): caps VERIFIED.
  note(AssuranceLabel.verified),

  /// Effect not analysable but no evidence of one: caps TESTED.
  unknown(AssuranceLabel.tested),

  /// May differ, human must judge: caps REVIEW.
  review(AssuranceLabel.review),

  /// Known behaviour change: UNSAFE.
  hard(AssuranceLabel.unsafe);

  const HazardSeverity(this.cap);
  final AssuranceLabel cap;
}

/// One effect/context hazard found by L3 (or contributed by L1/L2).
class Hazard {
  const Hazard(this.id, this.severity, this.message, {this.layer = 'L3'});
  final String id;
  final HazardSeverity severity;
  final String message;
  final String layer;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'severity': severity.name,
        'message': message,
        'layer': layer,
      };
}

/// What to assess: one occurrence, one replacement.
class AssureRequest {
  const AssureRequest({
    required this.source,
    required this.start,
    required this.end,
    required this.replacement,
    this.utilSource,
    this.utilIsMember,
    this.filePath,
    this.projectRoot,
    this.importUri,
    this.allowExec = false,
    this.runProjectTests = false,
    this.resolve = true,
    this.freeVarTypes = const <String, String>{},
    this.differentialRunner,
    this.testRunner,
    this.layerTimeout = const Duration(seconds: 120),
  });

  /// Full text of the file containing the original snippet.
  final String source;

  /// Range of the original snippet in [source].
  final int start;
  final int end;

  /// Replacement call text (expression or statement).
  final String replacement;

  /// Source of the util (function, extension member or getter) being called;
  /// without it L1 is skipped (REVIEW cap).
  final String? utilSource;

  /// Override for extension/class-member util (receiver form); inferred when null.
  final bool? utilIsMember;

  /// Absolute path of the file (needed for L2/L5).
  final String? filePath;

  /// Package root for resolution and test copies.
  final String? projectRoot;

  /// Import the replacement needs (added in L2 if absent).
  final String? importUri;

  /// Opt-in for L4 (executes generated code). Never run without it.
  final bool allowExec;

  /// Opt-in for L5 (runs `dart test` in a temp copy).
  final bool runProjectTests;

  /// Allow L2/L3 to use the analyzer on [projectRoot].
  final bool resolve;

  /// Free variable name -> Dart type, for L4 probes.
  final Map<String, String> freeVarTypes;

  /// Injected differential runner (tests); default uses the verify sandbox.
  final DifferentialRunner? differentialRunner;

  /// Injected project-test runner (tests).
  final ProjectTestRunner? testRunner;
  final Duration layerTimeout;

  String get original => source.substring(start, end);
}

/// Result of an L4 run.
class DifferentialOutcome {
  const DifferentialOutcome({
    required this.cases,
    required this.mismatches,
    this.counterexample,
    this.note,
  });
  final int cases;
  final int mismatches;
  final String? counterexample;
  final String? note;
}

/// Runs original vs replacement on generated inputs; only called when
/// [AssureRequest.allowExec] is true.
typedef DifferentialRunner = Future<DifferentialOutcome> Function(
  AssureRequest request,
);

/// Result of L5.
class TestOutcome {
  const TestOutcome({
    required this.selected,
    required this.baselineFailures,
    required this.newFailures,
    required this.covered,
    this.flaky = const <String>[],
    this.timedOut = false,
    this.note,
  });
  final List<String> selected;
  final List<String> baselineFailures;
  final List<String> newFailures;

  /// True when the changed lines are referenced by a selected test.
  final bool covered;
  final List<String> flaky;
  final bool timedOut;
  final String? note;
}

typedef ProjectTestRunner = Future<TestOutcome> Function(AssureRequest request);

/// Final assessment.
class Assurance {
  Assurance({
    required this.label,
    required this.layers,
    required this.hazards,
    this.paramNotes = const <String>[],
  });

  final AssuranceLabel label;
  final List<LayerResult> layers;
  final List<Hazard> hazards;
  final List<String> paramNotes;

  String get safety => label.safety;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'label': label.text,
        'layers': layers.map((LayerResult l) => l.toJson()).toList(),
        'hazards': hazards.map((Hazard h) => h.toJson()).toList(),
        if (paramNotes.isNotEmpty) 'paramNotes': paramNotes,
      };
}
