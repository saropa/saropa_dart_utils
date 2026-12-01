/// Read-only explain / why-not / cluster-diff engines (see WIRING.md).
///
/// Design rule: nothing here is called on the hot path. Every answer is
/// produced by *replaying* the analysis for one file / one cluster with
/// tracing turned on, using only public APIs of match / normalize / clones.
library;

export 'cluster_diff.dart';
export 'explain_engine.dart';
export 'provenance.dart';
export 'why_not.dart';
