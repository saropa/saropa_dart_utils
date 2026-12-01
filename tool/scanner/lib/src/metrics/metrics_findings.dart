/// Turns [FileMetrics] into `metric:<name>` Findings using [MetricsConfig].
library;

import '../models.dart';
import 'function_metrics.dart';
import 'metrics_config.dart';

/// Finding `kind` for a metric name.
String metricKind(String metric) => 'metric:$metric';

/// Finding `ruleId` for a metric name.
String metricRuleId(String metric) => 'metrics.$metric';

/// Findings for one file (empty when `config.enabled` is false).
List<Finding> metricsFindings(FileMetrics fm, MetricsConfig config) {
  if (!config.enabled) return const <Finding>[];
  final out = <Finding>[];
  for (final f in fm.functions) {
    if (config.excludeNames.contains(_shortName(f))) continue;
    _check(out, f, MetricNames.cyclomatic, f.cyclomatic, config.cyclomatic);
    _check(out, f, MetricNames.cognitive, f.cognitive, config.cognitive);
    _check(out, f, MetricNames.nesting, f.maxNesting, config.nesting);
    if (f.isBuild && !config.buildSize.isOff) {
      _check(out, f, MetricNames.buildSize, f.loc, config.buildSize);
    } else {
      _check(out, f, MetricNames.loc, f.loc, config.loc);
    }
    _check(out, f, MetricNames.statements, f.statements, config.statements);
    // saropa_lints skips parameter lists with no required parameter.
    if (f.requiredParams > 0) {
      _check(out, f, MetricNames.params, f.params, config.params);
    }
    _check(out, f, MetricNames.returns, f.returns, config.returns);
    final h = f.halstead;
    if (h != null) {
      _check(out, f, MetricNames.halstead, h.volume.round(),
          config.halsteadVolume);
    }
  }
  for (final c in fm.classes) {
    final sf = config.classFields.severityFor(c.fields);
    final sm = config.classMethods.severityFor(c.methods);
    if (sf == null && sm == null) continue;
    final severity = (sf == 'warning' || sm == 'warning') ? 'warning' : 'info';
    out.add(Finding(
      kind: metricKind(MetricNames.godClass),
      ruleId: metricRuleId(MetricNames.godClass),
      file: c.file,
      range: c.nameRange,
      severity: severity,
      message: 'Class `${c.name}` declares ${c.fields} fields and '
          '${c.methods} methods (limits ${_lim(config.classFields)} fields / '
          '${_lim(config.classMethods)} methods); consider splitting it. '
          '[saropa_lints: avoid_god_class]',
      snippet: c.name,
      hash: 'godClass|${c.name}',
      confidence: 1.0,
    ));
  }
  return out;
}

String _shortName(FunctionMetrics f) {
  final i = f.name.lastIndexOf('.');
  return i < 0 ? f.name : f.name.substring(i + 1);
}

String _lim(Bound b) => '${b.warning ?? b.info}';

String _label(String metric) {
  switch (metric) {
    case MetricNames.cyclomatic:
      return 'Cyclomatic complexity';
    case MetricNames.cognitive:
      return 'Cognitive complexity';
    case MetricNames.nesting:
      return 'Nesting depth';
    case MetricNames.loc:
      return 'Code lines';
    case MetricNames.statements:
      return 'Statement count';
    case MetricNames.params:
      return 'Parameter count';
    case MetricNames.returns:
      return 'Return count';
    case MetricNames.buildSize:
      return 'Build method size (code lines)';
    case MetricNames.halstead:
      return 'Halstead volume';
  }
  return metric;
}

void _check(
  List<Finding> out,
  FunctionMetrics f,
  String metric,
  int value,
  Bound bound,
) {
  final severity = bound.severityFor(value);
  if (severity == null) return;
  final also = kSaropaLintsRuleFor[metric];
  out.add(Finding(
    kind: metricKind(metric),
    ruleId: metricRuleId(metric),
    file: f.file,
    range: f.nameRange,
    severity: severity,
    message: '${_label(metric)} $value in `${f.name}` exceeds '
        '${bound.exceeded(value)}.'
        '${also == null ? '' : ' [saropa_lints: $also]'}',
    snippet: f.name,
    hash: '$metric|${f.name}',
    confidence: 1.0,
  ));
}
