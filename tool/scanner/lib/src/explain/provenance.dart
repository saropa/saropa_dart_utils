/// Config provenance + run.log event schema used by `doctor` / `--trace`.
library;

import 'dart:convert';

/// A config value together with the layer that supplied it.
class Sourced<T> {
  const Sourced(this.value, this.source);
  final T value;

  /// e.g. `default`, `analysis_options.yaml:12`, `saropa_scan.yaml:3`, `env:SAROPA_SCAN_X`, `cli:--min-confidence`.
  final String source;
  @override
  String toString() => '$value  <- $source';
}

/// Merges layers (lowest precedence first); each key remembers who won.
Map<String, Sourced<Object?>> mergeWithProvenance(
  List<(String source, Map<String, Object?> values)> layers,
) {
  final out = <String, Sourced<Object?>>{};
  for (final (src, vals) in layers) {
    vals.forEach((k, v) => out[k] = Sourced(v, src));
  }
  return out;
}

/// First exclude glob (in order) that matches [path]; null = not excluded.
/// [matches] is injected so the caller supplies config.dart's glob engine.
String? excludingGlob(
  String path,
  List<String> globs,
  bool Function(String glob, String path) matches,
) {
  for (final g in globs) {
    if (matches(g, path)) return g;
  }
  return null;
}

/// One JSONL line of run.log. Stable keys: t (ms since start), ev, and
/// event-specific fields. Hot-path events are aggregated, never per token.
String runLogLine(
  int tMs,
  String ev, [
  Map<String, Object?> fields = const {},
]) =>
    jsonEncode({'t': tMs, 'ev': ev, ...fields});
