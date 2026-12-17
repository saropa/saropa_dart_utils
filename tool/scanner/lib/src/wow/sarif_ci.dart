// Feature 2: SARIF 2.1.0 + GitHub Actions annotations + baseline CI gate.
// CLI: scan --format sarif | --format github ; scan --baseline f ; ci-init.
import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../report/report.dart' as rep;
import 'common.dart';
import '../state_dir.dart';
import '../json_access.dart'; // jsonReq: lint-clean map reads

String _level(Finding f) => f['severity'] == 'warning' ? 'warning' : 'note';

/// Converts findings to a SARIF 2.1.0 log (Map, ready for jsonEncode).
Map<String, dynamic> toSarif(List<Finding> findings, {String? toolVersion}) {
  final Map<String, Map<String, dynamic>> rules =
      <String, Map<String, dynamic>>{};
  for (final Finding f in findings) {
    final String id =
        (f['ruleId'] as String?) ?? (f['kind'] as String? ?? 'unknown');
    // Same rule metadata as report.renderSarif: the reason (catalog `why`)
    // becomes the rule's fullDescription/help when the finding carries one.
    final String why = (f['why'] as String?) ?? '';
    rules.putIfAbsent(
      id,
      () => <String, dynamic>{
        'id': id,
        'shortDescription': <String, String>{'text': id},
        if (why.isNotEmpty) 'fullDescription': <String, String>{'text': why},
        if (why.isNotEmpty) 'help': <String, String>{'text': why},
      },
    );
  }
  return <String, dynamic>{
    r'$schema': 'https://json.schemastore.org/sarif-2.1.0.json',
    'version': '2.1.0',
    'runs': <dynamic>[
      <String, dynamic>{
        'tool': <String, dynamic>{
          'driver': <String, dynamic>{
            'name': 'saropa_scan',
            'version': toolVersion ?? rep.toolVersion,
            'informationUri': 'https://github.com/saropa/saropa_dart_utils',
            'rules': rules.values.toList(),
          },
        },
        'results': <dynamic>[for (final Finding f in findings) _result(f)],
      },
    ],
  };
}

Map<String, dynamic> _result(Finding f) {
  final Map<dynamic, dynamic> r = (f['range'] as Map?) ?? <String, int>{};
  final int sl = findingStartLine(f);
  return <String, dynamic>{
    'ruleId': f['ruleId'] ?? f['kind'],
    'level': _level(f),
    'message': <String, String>{'text': (f['message'] as String?) ?? ''},
    'locations': <dynamic>[
      <String, dynamic>{
        'physicalLocation': <String, dynamic>{
          'artifactLocation': <String, String>{'uri': findingFile(f)},
          'region': <String, int>{
            'startLine': sl,
            'startColumn': (r['startCol'] as int?) ?? 1,
            'endLine': findingEndLine(f),
            if (r['endCol'] is int) 'endColumn': jsonReq<int>(r, 'endCol'),
          },
        },
      },
    ],
    'partialFingerprints': <String, String>{'saropaScan/v1': baselineKey(f)},
  };
}

String _escData(String s) =>
    s.replaceAll('%', '%25').replaceAll('\r', '%0D').replaceAll('\n', '%0A');
String _escProp(String s) =>
    _escData(s).replaceAll(':', '%3A').replaceAll(',', '%2C');

/// GitHub Actions workflow-command annotation lines (`::warning file=...`).
List<String> githubAnnotations(List<Finding> findings) => <String>[
      for (final Finding f in findings)
        '::${f['severity'] == 'warning' ? 'warning' : 'notice'} '
            'file=${_escProp(findingFile(f))},line=${findingStartLine(f)},endLine=${findingEndLine(f)},'
            'title=${_escProp((f['ruleId'] as String?) ?? 'saropa_scan')}::${_escData((f['message'] as String?) ?? '')}',
    ];

/// Line-number independent identity so baselines survive unrelated edits.
String baselineKey(Finding f) {
  final String basis = (f['hash'] as String?) ??
      ((f['snippet'] as String?) ?? '').replaceAll(RegExp(r'\s+'), ' ').trim();
  return sha256
      .convert(utf8.encode('v1|${f['ruleId']}|${findingFile(f)}|$basis'))
      .toString()
      .substring(0, 32);
}

/// Baseline JSON: multiset of keys (key -> accepted count).
Map<String, dynamic> createBaseline(List<Finding> findings) {
  final Map<String, int> counts = <String, int>{};
  for (final Finding f in findings) {
    counts.update(baselineKey(f), (int v) => v + 1, ifAbsent: () => 1);
  }
  return <String, dynamic>{'version': 1, 'accepted': counts};
}

/// Result of the CI gate.
class GateResult {
  GateResult(this.newFindings, this.suppressed, this.exitCode);
  final List<Finding> newFindings;
  final int suppressed;

  /// 0 clean, 1 new findings at/above threshold.
  final int exitCode;
}

/// Gate: only findings beyond the baseline (per key count) are "new".
/// [failOn] is 'info' or 'warning': minimum severity that fails the build.
GateResult gate(
  List<Finding> findings,
  Map<String, dynamic>? baseline, {
  String failOn = 'warning',
}) {
  final Map<String, int> budget = <String, int>{
    for (final MapEntry<String, dynamic> e
        in ((baseline?['accepted'] as Map?) ?? const <String, dynamic>{})
            .cast<String, dynamic>()
            .entries)
      e.key: e.value as int,
  };
  final List<Finding> fresh = <Finding>[];
  int suppressed = 0;
  for (final Finding f in findings) {
    final String k = baselineKey(f);
    final int left = budget[k] ?? 0;
    if (left > 0) {
      budget[k] = left - 1;
      suppressed++;
    } else {
      fresh.add(f);
    }
  }
  final bool fails = fresh.any(
    (Finding f) => failOn == 'info' || f['severity'] == 'warning',
  );
  return GateResult(fresh, suppressed, fails ? 1 : 0);
}

/// Ready-to-use GitHub Actions workflow (SARIF upload + PR annotations + gate).
String githubWorkflowYaml({
  String baselineFile = '$stateDirName/baseline.json',
  String dartVersion = 'stable',
}) =>
    '''
name: saropa_scan
on:
  pull_request:
  push:
    branches: [main]
permissions:
  contents: read
  security-events: write
jobs:
  scan:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - uses: dart-lang/setup-dart@v1
        with:
          sdk: $dartVersion
      - run: dart pub get
      - name: Scan (annotations + gate against baseline)
        run: dart run saropa_scan scan --format github --baseline $baselineFile
      - name: Scan (SARIF)
        if: always()
        run: dart run saropa_scan scan --format sarif --baseline $baselineFile > saropa_scan.sarif
      - uses: github/codeql-action/upload-sarif@v3
        if: always()
        with:
          sarif_file: saropa_scan.sarif
''';

/// Convenience: SARIF as pretty JSON text.
String sarifText(List<Finding> findings) =>
    const JsonEncoder.withIndent('  ').convert(toSarif(findings));
