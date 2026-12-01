/// Thresholds and options for the native metrics engine.
///
/// Defaults are aligned with saropa_lints where it defines a number (see
/// plans/scanner/METRICS_LINTS_INTEGRATION.md). A value is reported when it is
/// strictly greater than a bound.
library;

/// Metric names; used in ruleIds (`metrics.<name>`) and kinds (`metric:<name>`).
class MetricNames {
  const MetricNames._();
  static const String cyclomatic = 'cyclomatic';
  static const String cognitive = 'cognitive';
  static const String nesting = 'nesting';
  static const String loc = 'loc';
  static const String statements = 'statements';
  static const String params = 'params';
  static const String returns = 'returns';
  static const String buildSize = 'buildSize';
  static const String godClass = 'godClass';
  static const String halstead = 'halstead';

  static const List<String> all = <String>[
    cyclomatic,
    cognitive,
    nesting,
    loc,
    statements,
    params,
    returns,
    buildSize,
    godClass,
    halstead,
  ];
}

/// Equivalent saropa_lints rule for a metric, where one exists.
const Map<String, String> kSaropaLintsRuleFor = <String, String>{
  MetricNames.cyclomatic: 'avoid_high_cyclomatic_complexity',
  MetricNames.nesting: 'avoid_deep_nesting',
  MetricNames.loc: 'avoid_long_functions',
  MetricNames.params: 'avoid_long_parameter_list',
  MetricNames.godClass: 'avoid_god_class',
};

/// Bump when metric definitions change (part of any cache key).
const int kMetricsVersion = 1;

/// `info` / `warning` bounds; a null bound is not checked.
class Bound {
  const Bound({this.info, this.warning});

  /// No finding is ever produced.
  static const Bound off = Bound();

  final num? info;
  final num? warning;

  bool get isOff => info == null && warning == null;

  /// `warning`, `info` or null for [value].
  String? severityFor(num value) {
    final w = warning;
    if (w != null && value > w) return 'warning';
    final i = info;
    if (i != null && value > i) return 'info';
    return null;
  }

  /// The bound that [value] exceeded (for messages).
  num? exceeded(num value) {
    final w = warning;
    if (w != null && value > w) return w;
    return info;
  }
}

/// All options. Immutable; build with [MetricsConfig.fromMap] or the defaults.
class MetricsConfig {
  const MetricsConfig({
    this.enabled = true,
    this.cyclomatic = const Bound(info: 10, warning: 15),
    this.cognitive = const Bound(info: 15, warning: 25),
    this.nesting = const Bound(info: 4, warning: 5),
    this.loc = const Bound(info: 60, warning: 100),
    this.statements = const Bound(info: 50, warning: 100),
    this.params = const Bound(info: 4, warning: 5),
    this.returns = const Bound(info: 5, warning: 8),
    this.buildSize = const Bound(info: 60, warning: 100),
    this.classFields = const Bound(info: 10, warning: 15),
    this.classMethods = const Bound(info: 15, warning: 20),
    this.halsteadVolume = Bound.off,
    this.halstead = false,
    this.flatSwitchWeight = 0.2,
    this.cyclomaticExtended = false,
    this.excludeNames = const <String>{'copyWith'},
    this.warnings = const <String>[],
  });

  factory MetricsConfig.fromMap(Object? raw) {
    if (raw is! Map) return const MetricsConfig();
    const d = MetricsConfig();
    final warns = <String>[];
    Bound b(String key, Bound dflt) {
      if (!raw.containsKey(key)) return dflt;
      return _parseBound(raw[key], dflt, key, warns);
    }

    final halsteadRaw = raw['halstead'];
    final classRaw = raw['god_class'];
    var fields = d.classFields;
    var methods = d.classMethods;
    if (classRaw is Map) {
      fields = _parseBound(classRaw['fields'], fields, 'god_class.fields', warns);
      methods =
          _parseBound(classRaw['methods'], methods, 'god_class.methods', warns);
    } else if (classRaw == false || classRaw == 'off') {
      fields = Bound.off;
      methods = Bound.off;
    }
    final fsw = raw['flat_switch_weight'];
    final names = raw['exclude_names'];
    const known = <String>{
      'enabled', 'cyclomatic', 'cognitive', 'nesting', 'loc', 'statements', //
      'params', 'returns', 'build_size', 'god_class', 'halstead',
      'halstead_volume', 'flat_switch_weight', 'cyclomatic_extended',
      'exclude_names',
    };
    for (final k in raw.keys) {
      if (!known.contains(k)) warns.add('metrics: unknown key "$k"');
    }
    return MetricsConfig(
      enabled: raw['enabled'] != false,
      cyclomatic: b('cyclomatic', d.cyclomatic),
      cognitive: b('cognitive', d.cognitive),
      nesting: b('nesting', d.nesting),
      loc: b('loc', d.loc),
      statements: b('statements', d.statements),
      params: b('params', d.params),
      returns: b('returns', d.returns),
      buildSize: b('build_size', d.buildSize),
      classFields: fields,
      classMethods: methods,
      halsteadVolume: b('halstead_volume', d.halsteadVolume),
      halstead: halsteadRaw == true || !b('halstead_volume', Bound.off).isOff,
      flatSwitchWeight: fsw is num ? fsw.toDouble() : d.flatSwitchWeight,
      cyclomaticExtended: raw['cyclomatic_extended'] == true,
      excludeNames: names is List
          ? names.map((e) => '$e').toSet()
          : d.excludeNames,
      warnings: warns,
    );
  }

  final bool enabled;
  final Bound cyclomatic;
  final Bound cognitive;
  final Bound nesting;
  final Bound loc;
  final Bound statements;
  final Bound params;
  final Bound returns;
  final Bound buildSize;
  final Bound classFields;
  final Bound classMethods;
  final Bound halsteadVolume;

  /// Collect Halstead-lite counts (costs a set insert per token).
  final bool halstead;

  /// Weight per case of a flat switch dispatch table (saropa_lints: 0.2).
  final double flatSwitchWeight;

  /// Also count switch-expression arms and collection if/for in cyclomatic.
  final bool cyclomaticExtended;

  /// Function names never reported (records are still produced).
  final Set<String> excludeNames;

  /// Problems found while parsing the config map.
  final List<String> warnings;

  /// Stable text for cache keys.
  String get cacheKey => [
        kMetricsVersion,
        enabled,
        halstead,
        flatSwitchWeight,
        cyclomaticExtended,
      ].join('|');

  static Bound _parseBound(
    Object? v,
    Bound dflt,
    String key,
    List<String> warns,
  ) {
    if (v == null) return dflt;
    if (v == false || v == 'off') return Bound.off;
    if (v is num) return Bound(info: dflt.info == null ? null : _info(v, dflt), warning: v);
    if (v is Map) {
      final i = v['info'];
      final w = v['warning'];
      if ((i != null && i is! num) || (w != null && w is! num)) {
        warns.add('metrics.$key: info/warning must be numbers');
        return dflt;
      }
      return Bound(info: i as num?, warning: w as num?);
    }
    warns.add('metrics.$key: expected a number, map or off');
    return dflt;
  }

  /// A bare number sets `warning`; `info` keeps its default ratio (about 2/3)
  /// so one number still gives two severities.
  static num _info(num warning, Bound dflt) {
    final w = dflt.warning;
    final i = dflt.info;
    if (w == null || i == null || w == 0) return warning;
    final scaled = (warning * i / w).floor();
    return scaled < warning ? scaled : warning - 1;
  }
}
