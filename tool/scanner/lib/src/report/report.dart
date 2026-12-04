/// Report writers: text, json, jsonl, sarif, md, html; plus the project log.
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../models.dart';
import '../state_dir.dart';
import '../json_access.dart'; // jsonReq/jsonOpt: lint-clean JSON reads

const String toolVersion = '0.1.0';
const JsonEncoder _pretty = JsonEncoder.withIndent('  ');

/// `summary.resolve`: outcome of receiver-type verification.
///
/// `hiddenTypeAmbiguous` counts type-ambiguous findings hidden by the default confidence
/// threshold; it is always 0 with `--all` (or `--min-confidence`) because nothing is hidden then.
Map<String, dynamic> resolveSummary({
  int confirmed = 0,
  int dropped = 0,
  int unresolved = 0,
  int hiddenTypeAmbiguous = 0,
}) =>
    <String, dynamic>{
      'confirmed': confirmed,
      'dropped': dropped,
      'unresolved': unresolved,
      'hiddenTypeAmbiguous': hiddenTypeAmbiguous,
    };

/// `summary.libmatch`: library-match findings shown by tier (`exact` = proven/exact/literal copies,
/// `near` = near copies shown) and `dropped` = candidates removed (own helpers, hidden near matches).
Map<String, dynamic> libmatchSummary({
  int exact = 0,
  int near = 0,
  int dropped = 0,
}) =>
    <String, dynamic>{'exact': exact, 'near': near, 'dropped': dropped};

/// The text-footer clause for [resolveSummary] (null when there is nothing to say); keeps the
/// text footer and the JSON counts on one source.
String? renderResolveLine(Map<String, dynamic> r) {
  final dropped = jsonOpt<int>(r, 'dropped') ?? 0;
  final unresolved = jsonOpt<int>(r, 'unresolved') ?? 0;
  if (dropped == 0 && unresolved == 0) return null;
  return 'type check: ${r['confirmed']} confirmed, $dropped dropped (wrong receiver type)'
      '${unresolved > 0 ? ', $unresolved unresolved (confidence lowered, fixes need review; run `dart pub get` in the project for exact types)' : ''}.';
}

/// Summary counters shared by all formats.
Map<String, dynamic> summarize(
  List<Finding> findings, {
  int filesScanned = 0,
  Map<String, dynamic>? resolve,
  Map<String, dynamic>? libmatch,
}) {
  final byRule = <String, int>{};
  final bySeverity = <String, int>{};
  var fixable = 0;
  for (final f in findings) {
    byRule[f.ruleId] = (byRule[f.ruleId] ?? 0) + 1;
    bySeverity[f.severity] = (bySeverity[f.severity] ?? 0) + 1;
    if (f.fix != null && f.fix!.edits.isNotEmpty) fixable++;
  }
  final utils = findings.where(isUtilsOpportunity).toList();
  final byUtil = <String, int>{};
  var needsUpgrade = 0;
  for (final f in utils) {
    final u = utilOf(f);
    byUtil[u] = (byUtil[u] ?? 0) + 1;
    if (f.extra['needsUpgrade'] != null) needsUpgrade++;
  }
  final clusters = <Object>{
    for (final f in findings)
      if (isRepeatedCode(f))
        // Cast to Object?: Map<dynamic,dynamic>['id'] is dynamic, which is not
        // assignable to the Set<Object> element type. Falls back to the hash.
        // jsonOpt: null when cluster is absent/not a Map, then falls back to hash.
        jsonOpt<Object>(
              jsonOpt<Map<dynamic, dynamic>>(f.extra, 'cluster') ??
                  <dynamic, dynamic>{},
              'id',
            ) ??
            f.hash,
  };
  return <String, dynamic>{
    'total': findings.length,
    'filesScanned': filesScanned,
    'fixable': fixable,
    'bySeverity': bySeverity,
    'byRule': byRule,
    // Peer headline counters: saropa_dart_utils opportunities and repeated code.
    'utilsOpportunities': utils.length,
    'utilsOpportunityFiles': utils.map((f) => f.file).toSet().length,
    'byUtil': byUtil,
    'needsUpgrade': needsUpgrade,
    'repeatedCodeClusters': clusters.length,
    if (resolve != null) 'resolve': resolve,
    if (libmatch != null) 'libmatch': libmatch,
  };
}

/// A place where code could use a `saropa_dart_utils` member.
bool isUtilsOpportunity(Finding f) => f.kind == 'replaceable';

/// A member of a repeated-code (duplicate / near-duplicate) cluster.
bool isRepeatedCode(Finding f) =>
    f.kind == 'duplicate' || f.kind == 'near-duplicate';

/// The util a finding recommends (qualified member name), else its rule id.
String utilOf(Finding f) {
  final u = f.extra['util'];
  if (u is String && u.isNotEmpty) return u;
  final ev = f.extra['libmatch'];
  if (ev is Map && ev['util'] is String) return jsonReq<String>(ev, 'util');
  return f.ruleId;
}

/// Headline: utils opportunities first, repeated code second.
String renderHeadline(List<Finding> findings) {
  final s = summarize(findings);
  final n = jsonReq<int>(s, 'utilsOpportunities');
  final m = jsonReq<int>(s, 'utilsOpportunityFiles');
  final k = jsonReq<int>(s, 'repeatedCodeClusters');
  final up = jsonReq<int>(s, 'needsUpgrade');
  final parts = <String>[
    '$n ${n == 1 ? 'opportunity' : 'opportunities'} to use saropa_dart_utils in $m ${m == 1 ? 'file' : 'files'}'
        '${up > 0 ? ' ($up need a newer saropa_dart_utils)' : ''}',
    if (k > 0)
      '$k repeated-code ${k == 1 ? 'cluster' : 'clusters'} worth extracting in '
          '${findings.where(isRepeatedCode).map((f) => f.file).toSet().length} files',
  ];
  return parts.join('; ');
}

/// Machine-readable document: `{version, tool, root, summary, findings}`.
Map<String, dynamic> toJsonDocument(
  List<Finding> findings, {
  String root = '',
  int filesScanned = 0,
  Map<String, dynamic>? meta,
  Map<String, dynamic>? resolve,
  Map<String, dynamic>? libmatch,
}) =>
    <String, dynamic>{
      'version': 1,
      'tool': 'saropa_scan',
      'toolVersion': toolVersion,
      'root': root,
      'summary': summarize(
        findings,
        filesScanned: filesScanned,
        resolve: resolve,
        libmatch: libmatch,
      ),
      'findings': findings.map((f) => f.toJson()).toList(),
      ...?meta,
    };

String renderJson(
  List<Finding> findings, {
  String root = '',
  int filesScanned = 0,
  Map<String, dynamic>? meta,
  Map<String, dynamic>? resolve,
  Map<String, dynamic>? libmatch,
}) =>
    _pretty.convert(
      toJsonDocument(
        findings,
        root: root,
        filesScanned: filesScanned,
        meta: meta,
        resolve: resolve,
        libmatch: libmatch,
      ),
    );

/// One Finding JSON object per line.
String renderJsonl(List<Finding> findings) =>
    findings.map((f) => jsonEncode(f.toJson())).join('\n') +
    (findings.isEmpty ? '' : '\n');

/// Shortens the replacement code quoted in a message (`Replace with \`...\``):
/// at most two lines and [maxChars] characters; the full text stays in json/sarif.
String truncateReplacement(String message, {int maxChars = 100}) {
  return message.replaceAllMapped(RegExp(r'`([^`]*)`', dotAll: true), (m) {
    final lines = m.group(1)!.split('\n');
    var body = lines.take(2).join(' ').replaceAll(RegExp(r'\s+'), ' ').trim();
    var cut = lines.length > 2;
    if (body.length > maxChars) {
      body = body.substring(0, maxChars).trimRight();
      cut = true;
    }
    return '`$body${cut ? ' ...' : ''}`';
  });
}

/// Distinct files named by [findings] (their own file plus related locations).
int distinctFiles(List<Finding> findings) => <String>{
      for (final f in findings) ...<String>[
        f.file,
        for (final r in f.related) r.file,
      ],
    }.length;

/// One-line run summary: `N findings in M files (S scanned), K hidden ...`.
String renderFooter(
  List<Finding> findings, {
  int filesScanned = 0,
  int hidden = 0,
  Duration? elapsed,
  String? catalogVersion,
  bool hiddenByDefault = true,
  bool utilsHeadline = false,
}) {
  final s = summarize(findings, filesScanned: filesScanned);
  final total = findings.length;
  final files = distinctFiles(findings);
  final repeatedOnly = findings.isNotEmpty && findings.every(isRepeatedCode);
  final String lead;
  if (utilsHeadline) {
    lead =
        '${renderHeadline(findings)}${filesScanned > 0 ? ' ($filesScanned scanned)' : ''}';
  } else if (repeatedOnly) {
    final k = jsonReq<int>(s, 'repeatedCodeClusters');
    lead =
        '$k repeated-code ${k == 1 ? 'cluster' : 'clusters'} worth extracting ($total ${total == 1 ? 'location' : 'locations'}) '
        'in $files ${files == 1 ? 'file' : 'files'}${filesScanned > 0 ? ' ($filesScanned scanned)' : ''}';
  } else {
    lead =
        '$total ${total == 1 ? 'finding' : 'findings'} in $files ${files == 1 ? 'file' : 'files'}'
        '${filesScanned > 0 ? ' ($filesScanned scanned)' : ''}';
  }
  final parts = <String>[
    lead,
    if (hidden > 0)
      '$hidden hidden low-confidence${hiddenByDefault ? ' (--all to show)' : ''}',
    '${s['fixable']} fixable',
    if (elapsed != null)
      '${(elapsed.inMilliseconds / 1000).toStringAsFixed(1)}s',
    if (catalogVersion != null) 'catalog $catalogVersion',
  ];
  return parts.join(', ');
}

const String utilsSectionTitle = 'Opportunities to use saropa_dart_utils';
const String repeatedSectionTitle = 'Repeated code worth extracting';

/// Findings split into the two peer report sections (others stay with the first).
(List<Finding>, List<Finding>) splitSections(List<Finding> findings) => (
      findings.where((f) => !isRepeatedCode(f)).toList(),
      findings.where(isRepeatedCode).toList(),
    );

String renderText(
  List<Finding> findings, {
  int filesScanned = 0,
  bool footer = true,
  bool truncate = true,
  bool sections = false,
}) {
  final sb = StringBuffer();
  void line(Finding f) {
    final fixTag =
        f.fix == null || f.fix!.edits.isEmpty ? '' : ' [fix:${f.fix!.safety}]';
    final nu = f.extra['needsUpgrade'];
    final up =
        nu is Map ? ' [needs saropa_dart_utils >=${nu['minVersion']}]' : '';
    final msg = truncate ? truncateReplacement(f.message) : f.message;
    sb.writeln(
      '${f.file}:${f.range.startLine}:${f.range.startCol}: ${f.severity}: $msg (${f.ruleId})$fixTag$up',
    );
  }

  if (sections) {
    final (utils, repeated) = splitSections(findings);
    sb.writeln(
      '== $utilsSectionTitle (${summarize(utils)['utilsOpportunities']}) ==',
    );
    utils.forEach(line);
    if (repeated.isNotEmpty) {
      sb.writeln();
      sb.writeln(
        '== $repeatedSectionTitle (${summarize(repeated)['repeatedCodeClusters']} clusters) ==',
      );
      repeated.forEach(line);
    }
  } else {
    findings.forEach(line);
  }
  if (footer)
    sb.writeln('${renderFooter(findings, filesScanned: filesScanned)}.');
  return sb.toString();
}

/// SARIF `artifactLocation.uri` is a URI reference: forward slashes, with
/// spaces and other reserved characters percent-encoded (Windows paths often
/// contain spaces); `/` and unreserved characters are kept.
String _sarifUri(String file) =>
    file.replaceAll('\\', '/').split('/').map(Uri.encodeComponent).join('/');

/// SARIF 2.1.0.
String renderSarif(List<Finding> findings) {
  final rules = <String, Finding>{};
  for (final f in findings) {
    rules.putIfAbsent(f.ruleId, () => f);
  }
  String level(String s) => s == 'warning' ? 'warning' : 'note';
  final doc = <String, dynamic>{
    r'$schema': 'https://json.schemastore.org/sarif-2.1.0.json',
    'version': '2.1.0',
    'runs': <dynamic>[
      <String, dynamic>{
        'tool': <String, dynamic>{
          'driver': <String, dynamic>{
            'name': 'saropa_scan',
            'version': toolVersion,
            'informationUri': 'https://github.com/saropa/saropa_dart_utils',
            'rules': [
              for (final r in rules.values)
                <String, dynamic>{
                  'id': r.ruleId,
                  'shortDescription': <String, dynamic>{'text': r.ruleId},
                  // The rule's reason: code-scanning UIs show fullDescription
                  // and help on the rule page, next to every result.
                  if (r.why.isNotEmpty) ...<String, dynamic>{
                    'fullDescription': <String, dynamic>{'text': r.why},
                    'help': <String, dynamic>{'text': r.why},
                  },
                  'defaultConfiguration': <String, dynamic>{
                    'level': level(r.severity),
                  },
                },
            ],
          },
        },
        'results': [
          for (final f in findings)
            <String, dynamic>{
              'ruleId': f.ruleId,
              'level': level(f.severity),
              'message': <String, dynamic>{'text': f.message},
              'locations': [
                <String, dynamic>{
                  'physicalLocation': <String, dynamic>{
                    'artifactLocation': <String, dynamic>{
                      'uri': _sarifUri(f.file),
                    },
                    'region': <String, dynamic>{
                      'startLine': f.range.startLine,
                      'startColumn': f.range.startCol,
                      'endLine': f.range.endLine,
                      'endColumn': f.range.endCol,
                    },
                  },
                },
              ],
              'partialFingerprints': <String, dynamic>{
                'saropaScan/v1': f.fingerprint,
              },
              if (f.fix != null && f.fix!.edits.isNotEmpty)
                'fixes': [
                  <String, dynamic>{
                    'description': <String, dynamic>{
                      'text': 'Replace (${f.fix!.safety})',
                    },
                    'artifactChanges': [
                      for (final e in f.fix!.edits)
                        <String, dynamic>{
                          'artifactLocation': <String, dynamic>{
                            'uri': _sarifUri(e.file),
                          },
                          'replacements': [
                            <String, dynamic>{
                              'deletedRegion': <String, dynamic>{
                                'startLine': e.range.startLine,
                                'startColumn': e.range.startCol,
                                'endLine': e.range.endLine,
                                'endColumn': e.range.endCol,
                              },
                              'insertedContent': <String, dynamic>{
                                'text': e.newText,
                              },
                            },
                          ],
                        },
                    ],
                  },
                ],
              'properties': <String, dynamic>{
                'confidence': f.confidence,
                'kind': f.kind,
              },
            },
        ],
      },
    ],
  };
  return _pretty.convert(doc);
}

String _mdEsc(String s) => s.replaceAll('|', r'\|').replaceAll('\n', ' ');

String renderMarkdown(
  List<Finding> findings, {
  int filesScanned = 0,
  bool sections = false,
}) {
  final s = summarize(findings, filesScanned: filesScanned);
  final sb = StringBuffer()
    ..writeln('# saropa_scan report')
    ..writeln();
  if (sections) {
    sb
      ..writeln('**${renderHeadline(findings)}**')
      ..writeln()
      ..writeln(
        '- Findings: **${s['total']}** in ${filesScanned > 0 ? filesScanned : distinctFiles(findings)} file(s)',
      )
      ..writeln('- Auto-fixable: **${s['fixable']}**')
      ..writeln();
    final (utils, repeated) = splitSections(findings);
    final byUtil = (jsonReq<Map<String, int>>(s, 'byUtil')).entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    sb.writeln('## $utilsSectionTitle (${s['utilsOpportunities']})\n');
    if (byUtil.isNotEmpty) {
      sb
        ..writeln('| saropa_dart_utils member | Opportunities |')
        ..writeln('| --- | ---: |');
      for (final e in byUtil) {
        sb.writeln('| `${e.key}` | ${e.value} |');
      }
      sb.writeln();
    }
    _mdTable(sb, utils);
    sb.writeln(
      '\n## $repeatedSectionTitle (${s['repeatedCodeClusters']} clusters)\n',
    );
    _mdTable(sb, repeated);
    return sb.toString();
  }
  sb
    ..writeln(
      '- Findings: **${s['total']}** in ${filesScanned > 0 ? filesScanned : distinctFiles(findings)} file(s)',
    )
    ..writeln('- Auto-fixable: **${s['fixable']}**')
    ..writeln();
  if (findings.isEmpty) {
    sb.writeln('No findings.');
    return sb.toString();
  }
  sb
    ..writeln('| Rule | Count |')
    ..writeln('| --- | ---: |');
  final rules = (jsonReq<Map<String, int>>(s, 'byRule')).entries.toList()
    ..sort((a, b) => b.value.compareTo(a.value));
  for (final e in rules) {
    sb.writeln('| `${e.key}` | ${e.value} |');
  }
  sb
    ..writeln()
    ..writeln('## Findings')
    ..writeln()
    ..writeln('| Location | Severity | Rule | Message |')
    ..writeln('| --- | --- | --- | --- |');
  for (final f in findings) {
    sb.writeln(
      '| `${f.file}:${f.range.startLine}` | ${f.severity} | `${f.ruleId}` | ${_mdEsc(f.message)} |',
    );
  }
  return sb.toString();
}

void _mdTable(StringBuffer sb, List<Finding> fs) {
  if (fs.isEmpty) {
    sb.writeln('None.');
    return;
  }
  sb
    ..writeln('| Location | Severity | Rule | Message |')
    ..writeln('| --- | --- | --- | --- |');
  for (final f in fs) {
    sb.writeln(
      '| `${f.file}:${f.range.startLine}` | ${f.severity} | `${f.ruleId}` | ${_mdEsc(f.message)} |',
    );
  }
}

String _h(String s) => s
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;');

String renderHtml(
  List<Finding> findings, {
  int filesScanned = 0,
  bool sections = false,
}) {
  final s = summarize(findings, filesScanned: filesScanned);
  final sb = StringBuffer()
    ..writeln('<!doctype html><html lang="en"><head><meta charset="utf-8">')
    ..writeln(
      '<meta name="viewport" content="width=device-width,initial-scale=1">',
    )
    ..writeln('<title>saropa_scan report</title><style>')
    ..writeln(
      ':root{color-scheme:light dark;--b:#ddd}body{font:14px system-ui,sans-serif;margin:16px;max-width:1100px}',
    )
    ..writeln(
      'table{border-collapse:collapse;width:100%}th,td{border-bottom:1px solid var(--b);padding:6px 8px;text-align:left;vertical-align:top}',
    )
    ..writeln(
      'code{font-family:ui-monospace,monospace}.warning{color:#b45309}.info{color:#2563eb}',
    )
    ..writeln('</style></head><body><h1>saropa_scan report</h1>')
    ..writeln(
      sections
          ? '<p><strong>${_h(renderHeadline(findings))}</strong></p>'
          : '<p>${s['total']} finding(s) in ${filesScanned > 0 ? filesScanned : distinctFiles(findings)} file(s); ${s['fixable']} auto-fixable.</p>',
    );
  if (sections) {
    final (utils, repeated) = splitSections(findings);
    void table(List<Finding> fs) {
      if (fs.isEmpty) {
        sb.writeln('<p>None.</p>');
        return;
      }
      sb.writeln(
        '<table><thead><tr><th>Location</th><th>Severity</th><th>Rule</th><th>Message</th><th>Snippet</th></tr></thead><tbody>',
      );
      for (final f in fs) {
        sb.writeln(
          '<tr><td><code>${_h(f.file)}:${f.range.startLine}:${f.range.startCol}</code></td>'
          '<td class="${_h(f.severity)}">${_h(f.severity)}</td><td><code>${_h(f.ruleId)}</code></td>'
          '<td>${_h(f.message)}</td><td><code>${_h(f.snippet)}</code></td></tr>',
        );
      }
      sb.writeln('</tbody></table>');
    }

    sb.writeln('<h2>$utilsSectionTitle (${s['utilsOpportunities']})</h2>');
    table(utils);
    sb.writeln(
      '<h2>$repeatedSectionTitle (${s['repeatedCodeClusters']} clusters)</h2>',
    );
    table(repeated);
    sb.writeln('</body></html>');
    return sb.toString();
  }
  if (findings.isEmpty) {
    sb.writeln('<p>No findings.</p></body></html>');
    return sb.toString();
  }
  sb.writeln(
    '<table><thead><tr><th>Location</th><th>Severity</th><th>Rule</th><th>Message</th><th>Snippet</th></tr></thead><tbody>',
  );
  for (final f in findings) {
    sb.writeln(
      '<tr><td><code>${_h(f.file)}:${f.range.startLine}:${f.range.startCol}</code></td>'
      '<td class="${_h(f.severity)}">${_h(f.severity)}</td><td><code>${_h(f.ruleId)}</code></td>'
      '<td>${_h(f.message)}</td><td><code>${_h(f.snippet)}</code></td></tr>',
    );
  }
  sb.writeln('</tbody></table></body></html>');
  return sb.toString();
}

/// Renders [findings] in [format] (`text|json|jsonl|sarif|md|html`).
String render(
  String format,
  List<Finding> findings, {
  String root = '',
  int filesScanned = 0,
  bool textFooter = true,
  bool sections = false,
  Map<String, dynamic>? meta,
  Map<String, dynamic>? resolve,
  Map<String, dynamic>? libmatch,
}) {
  switch (format) {
    case 'json':
      return '${renderJson(findings, root: root, filesScanned: filesScanned, meta: meta, resolve: resolve, libmatch: libmatch)}\n';
    case 'jsonl':
      return renderJsonl(findings);
    case 'sarif':
      return '${renderSarif(findings)}\n';
    case 'md':
      return renderMarkdown(
        findings,
        filesScanned: filesScanned,
        sections: sections,
      );
    case 'html':
      return renderHtml(
        findings,
        filesScanned: filesScanned,
        sections: sections,
      );
    case 'text':
      return renderText(
        findings,
        filesScanned: filesScanned,
        footer: textFooter,
        sections: sections,
      );
    default:
      throw ArgumentError('Unknown format: $format');
  }
}

/// Project log under `<root>/.saropa_scan/`: last_run.json, run.log, history/.
class ProjectLog {
  ProjectLog(this.root) : dir = p.join(root, '.saropa_scan');

  final String root;
  final String dir;

  /// Records one run. Never throws: logging must not fail a scan.
  void record({
    required String command,
    required List<Finding> findings,
    required int filesScanned,
    required int exitCode,
    required Duration elapsed,
    List<String> errors = const <String>[],
    DateTime? now,
  }) {
    try {
      final ts = (now ?? DateTime.now()).toUtc();
      final doc =
          toJsonDocument(findings, root: root, filesScanned: filesScanned)
            ..['command'] = command
            ..['exitCode'] = exitCode
            ..['timestamp'] = ts.toIso8601String()
            ..['elapsedMs'] = elapsed.inMilliseconds
            ..['errors'] = errors;
      final text = '${_pretty.convert(doc)}\n';
      // All writes go through the state gateway: symlinked .saropa_scan (or files in it) are refused.
      if (!writeStateText(root, 'last_run.json', text)) return;
      final stamp = ts.toIso8601String().replaceAll(RegExp(r'[:.]'), '-');
      writeStateText(root, p.join('history', '$stamp.json'), text);
      final summary = summarize(findings, filesScanned: filesScanned);
      appendStateText(
        root,
        'run.log',
        '${ts.toIso8601String()} $command exit=$exitCode findings=${summary['total']} '
            'fixable=${summary['fixable']} files=$filesScanned ms=${elapsed.inMilliseconds}'
            '${errors.isEmpty ? '' : ' errors=${errors.length}'}\n',
      );
    } on FileSystemException {
      // Read-only checkout etc.: ignore.
    }
  }
}
