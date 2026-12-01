// Feature 8b: auto-generated migration PR description + CHANGELOG entry.
// CLI: fix --pr-description out.md --changelog
import 'common.dart';
import 'impact.dart';

/// Applied-fix summary grouped by rule.
Map<String, List<Finding>> _byRule(List<Finding> fs) {
  final Map<String, List<Finding>> m = <String, List<Finding>>{};
  for (final Finding f in fs) {
    m
        .putIfAbsent((f['ruleId'] as String?) ?? 'unknown', () => <Finding>[])
        .add(f);
  }
  return m;
}

/// Markdown PR body for [applied] fixes. [attribution] is appended verbatim.
String buildPrDescription(
  List<Finding> applied, {
  String? libVersion,
  String attribution = '',
}) {
  final Impact tot = totalImpact(applied);
  final Map<String, List<Finding>> g = _byRule(applied);
  final Set<String> files = applied.map(findingFile).toSet();
  final Set<String> imports = <String>{
    for (final Finding f in applied)
      ...((f['fix'] as Map?)?['addImports'] as List<dynamic>? ??
              const <dynamic>[])
          .cast<String>(),
  };
  final int safe = applied
      .where((Finding f) => (f['fix'] as Map?)?['safety'] == 'safe')
      .length;
  final StringBuffer b = StringBuffer()
    ..writeln(
      '## Adopt saropa_dart_utils${libVersion == null ? '' : ' $libVersion'} helpers',
    )
    ..writeln()
    ..writeln(
      'Automated migration by `saropa_scan`: ${applied.length} hand-rolled snippet(s) in ${files.length} file(s) replaced with library utilities.',
    )
    ..writeln()
    ..writeln('### Impact (estimates)')
    ..writeln('- Lines removed: **${tot.locSaved}**')
    ..writeln('- Decision points removed: **${tot.complexityRemoved}**')
    ..writeln(
      '- Review/maintenance time saved: **~${tot.minutesSaved.round()} min**',
    )
    ..writeln('- Fix safety: $safe safe, ${applied.length - safe} reviewed')
    ..writeln()
    ..writeln('### Changes by rule')
    ..writeln('| Rule | Replacements | Files |')
    ..writeln('|---|---|---|');
  final List<MapEntry<String, List<Finding>>> rows = g.entries.toList()
    ..sort(
      (MapEntry<String, List<Finding>> a, MapEntry<String, List<Finding>> c) =>
          c.value.length.compareTo(a.value.length),
    );
  for (final MapEntry<String, List<Finding>> e in rows) {
    b.writeln(
      '| `${e.key}` | ${e.value.length} | ${e.value.map(findingFile).toSet().length} |',
    );
  }
  if (imports.isNotEmpty) {
    b
      ..writeln()
      ..writeln('### New imports');
    for (final String i in (imports.toList()..sort())) {
      b.writeln('- `$i`');
    }
  }
  b
    ..writeln()
    ..writeln('### Reviewer checklist')
    ..writeln('- [ ] Tests pass')
    ..writeln(
      '- [ ] Spot-check any `review`-safety replacements (null / whitespace edge cases)',
    );
  if (attribution.isNotEmpty)
    b
      ..writeln()
      ..writeln(attribution);
  return b.toString();
}

/// Keep-a-Changelog style entry.
String buildChangelogEntry(
  List<Finding> applied, {
  required String version,
  required String date,
}) {
  final Map<String, List<Finding>> g = _byRule(applied);
  final StringBuffer b = StringBuffer('## [$version] - $date\n\n### Changed\n');
  for (final MapEntry<String, List<Finding>> e in g.entries) {
    b.writeln(
      '- Replaced ${e.value.length} hand-rolled `${e.key}` pattern(s) with saropa_dart_utils.',
    );
  }
  return b.toString();
}
