/// Report writers: text, json, jsonl, sarif, md, html; plus the project log.
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../models.dart';

const String toolVersion = '0.1.0';
const JsonEncoder _pretty = JsonEncoder.withIndent('  ');

/// Summary counters shared by all formats.
Map<String, dynamic> summarize(List<Finding> findings, {int filesScanned = 0}) {
  final byRule = <String, int>{};
  final bySeverity = <String, int>{};
  var fixable = 0;
  for (final f in findings) {
    byRule[f.ruleId] = (byRule[f.ruleId] ?? 0) + 1;
    bySeverity[f.severity] = (bySeverity[f.severity] ?? 0) + 1;
    if (f.fix != null && f.fix!.edits.isNotEmpty) fixable++;
  }
  return <String, dynamic>{
    'total': findings.length,
    'filesScanned': filesScanned,
    'fixable': fixable,
    'bySeverity': bySeverity,
    'byRule': byRule,
  };
}

/// Machine-readable document: `{version, tool, root, summary, findings}`.
Map<String, dynamic> toJsonDocument(List<Finding> findings, {String root = '', int filesScanned = 0}) =>
    <String, dynamic>{
      'version': 1,
      'tool': 'saropa_scan',
      'toolVersion': toolVersion,
      'root': root,
      'summary': summarize(findings, filesScanned: filesScanned),
      'findings': findings.map((f) => f.toJson()).toList(),
    };

String renderJson(List<Finding> findings, {String root = '', int filesScanned = 0}) =>
    _pretty.convert(toJsonDocument(findings, root: root, filesScanned: filesScanned));

/// One Finding JSON object per line.
String renderJsonl(List<Finding> findings) =>
    findings.map((f) => jsonEncode(f.toJson())).join('\n') + (findings.isEmpty ? '' : '\n');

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
      for (final f in findings) ...<String>[f.file, for (final r in f.related) r.file],
    }.length;

/// One-line run summary: `N findings in M files (S scanned), K hidden ...`.
String renderFooter(
  List<Finding> findings, {
  int filesScanned = 0,
  int hidden = 0,
  Duration? elapsed,
  String? catalogVersion,
  bool hiddenByDefault = true,
}) {
  final s = summarize(findings, filesScanned: filesScanned);
  final total = findings.length;
  final files = distinctFiles(findings);
  final parts = <String>[
    '$total ${total == 1 ? 'finding' : 'findings'} in $files ${files == 1 ? 'file' : 'files'}'
        '${filesScanned > 0 ? ' ($filesScanned scanned)' : ''}',
    if (hidden > 0) '$hidden hidden low-confidence${hiddenByDefault ? ' (--all to show)' : ''}',
    '${s['fixable']} fixable',
    if (elapsed != null) '${(elapsed.inMilliseconds / 1000).toStringAsFixed(1)}s',
    if (catalogVersion != null) 'catalog $catalogVersion',
  ];
  return parts.join(', ');
}

String renderText(List<Finding> findings, {int filesScanned = 0, bool footer = true, bool truncate = true}) {
  final sb = StringBuffer();
  for (final f in findings) {
    final fixTag = f.fix == null || f.fix!.edits.isEmpty ? '' : ' [fix:${f.fix!.safety}]';
    final msg = truncate ? truncateReplacement(f.message) : f.message;
    sb.writeln('${f.file}:${f.range.startLine}:${f.range.startCol}: ${f.severity}: $msg (${f.ruleId})$fixTag');
  }
  if (footer) sb.writeln('${renderFooter(findings, filesScanned: filesScanned)}.');
  return sb.toString();
}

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
                  'defaultConfiguration': <String, dynamic>{'level': level(r.severity)},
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
                    'artifactLocation': <String, dynamic>{'uri': f.file},
                    'region': <String, dynamic>{
                      'startLine': f.range.startLine,
                      'startColumn': f.range.startCol,
                      'endLine': f.range.endLine,
                      'endColumn': f.range.endCol,
                    },
                  },
                },
              ],
              'partialFingerprints': <String, dynamic>{'saropaScan/v1': f.fingerprint},
              if (f.fix != null && f.fix!.edits.isNotEmpty)
                'fixes': [
                  <String, dynamic>{
                    'description': <String, dynamic>{'text': 'Replace (${f.fix!.safety})'},
                    'artifactChanges': [
                      for (final e in f.fix!.edits)
                        <String, dynamic>{
                          'artifactLocation': <String, dynamic>{'uri': e.file},
                          'replacements': [
                            <String, dynamic>{
                              'deletedRegion': <String, dynamic>{
                                'startLine': e.range.startLine,
                                'startColumn': e.range.startCol,
                                'endLine': e.range.endLine,
                                'endColumn': e.range.endCol,
                              },
                              'insertedContent': <String, dynamic>{'text': e.newText},
                            },
                        ],
                        },
                    ],
                  },
                ],
              'properties': <String, dynamic>{'confidence': f.confidence, 'kind': f.kind},
            },
        ],
      },
    ],
  };
  return _pretty.convert(doc);
}

String _mdEsc(String s) => s.replaceAll('|', r'\|').replaceAll('\n', ' ');

String renderMarkdown(List<Finding> findings, {int filesScanned = 0}) {
  final s = summarize(findings, filesScanned: filesScanned);
  final sb = StringBuffer()
    ..writeln('# saropa_scan report')
    ..writeln()
    ..writeln('- Findings: **${s['total']}** in ${filesScanned > 0 ? filesScanned : distinctFiles(findings)} file(s)')
    ..writeln('- Auto-fixable: **${s['fixable']}**')
    ..writeln();
  if (findings.isEmpty) {
    sb.writeln('No findings.');
    return sb.toString();
  }
  sb
    ..writeln('| Rule | Count |')
    ..writeln('| --- | ---: |');
  final rules = (s['byRule'] as Map<String, int>).entries.toList()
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
    sb.writeln('| `${f.file}:${f.range.startLine}` | ${f.severity} | `${f.ruleId}` | ${_mdEsc(f.message)} |');
  }
  return sb.toString();
}

String _h(String s) => s
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;');

String renderHtml(List<Finding> findings, {int filesScanned = 0}) {
  final s = summarize(findings, filesScanned: filesScanned);
  final sb = StringBuffer()
    ..writeln('<!doctype html><html lang="en"><head><meta charset="utf-8">')
    ..writeln('<meta name="viewport" content="width=device-width,initial-scale=1">')
    ..writeln('<title>saropa_scan report</title><style>')
    ..writeln(':root{color-scheme:light dark;--b:#ddd}body{font:14px system-ui,sans-serif;margin:16px;max-width:1100px}')
    ..writeln('table{border-collapse:collapse;width:100%}th,td{border-bottom:1px solid var(--b);padding:6px 8px;text-align:left;vertical-align:top}')
    ..writeln('code{font-family:ui-monospace,monospace}.warning{color:#b45309}.info{color:#2563eb}')
    ..writeln('</style></head><body><h1>saropa_scan report</h1>')
    ..writeln('<p>${s['total']} finding(s) in ${filesScanned > 0 ? filesScanned : distinctFiles(findings)} file(s); ${s['fixable']} auto-fixable.</p>');
  if (findings.isEmpty) {
    sb.writeln('<p>No findings.</p></body></html>');
    return sb.toString();
  }
  sb.writeln('<table><thead><tr><th>Location</th><th>Severity</th><th>Rule</th><th>Message</th><th>Snippet</th></tr></thead><tbody>');
  for (final f in findings) {
    sb.writeln('<tr><td><code>${_h(f.file)}:${f.range.startLine}:${f.range.startCol}</code></td>'
        '<td class="${_h(f.severity)}">${_h(f.severity)}</td><td><code>${_h(f.ruleId)}</code></td>'
        '<td>${_h(f.message)}</td><td><code>${_h(f.snippet)}</code></td></tr>');
  }
  sb.writeln('</tbody></table></body></html>');
  return sb.toString();
}

/// Renders [findings] in [format] (`text|json|jsonl|sarif|md|html`).
String render(String format, List<Finding> findings, {String root = '', int filesScanned = 0, bool textFooter = true}) {
  switch (format) {
    case 'json':
      return '${renderJson(findings, root: root, filesScanned: filesScanned)}\n';
    case 'jsonl':
      return renderJsonl(findings);
    case 'sarif':
      return '${renderSarif(findings)}\n';
    case 'md':
      return renderMarkdown(findings, filesScanned: filesScanned);
    case 'html':
      return renderHtml(findings, filesScanned: filesScanned);
    case 'text':
      return renderText(findings, filesScanned: filesScanned, footer: textFooter);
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
      final doc = toJsonDocument(findings, root: root, filesScanned: filesScanned)
        ..['command'] = command
        ..['exitCode'] = exitCode
        ..['timestamp'] = ts.toIso8601String()
        ..['elapsedMs'] = elapsed.inMilliseconds
        ..['errors'] = errors;
      Directory(p.join(dir, 'history')).createSync(recursive: true);
      final text = '${_pretty.convert(doc)}\n';
      File(p.join(dir, 'last_run.json')).writeAsStringSync(text);
      final stamp = ts.toIso8601String().replaceAll(RegExp(r'[:.]'), '-');
      File(p.join(dir, 'history', '$stamp.json')).writeAsStringSync(text);
      final summary = summarize(findings, filesScanned: filesScanned);
      File(p.join(dir, 'run.log')).writeAsStringSync(
        '${ts.toIso8601String()} $command exit=$exitCode findings=${summary['total']} '
        'fixable=${summary['fixable']} files=$filesScanned ms=${elapsed.inMilliseconds}'
        '${errors.isEmpty ? '' : ' errors=${errors.length}'}\n',
        mode: FileMode.append,
      );
    } on FileSystemException {
      // Read-only checkout etc.: ignore.
    }
  }
}
