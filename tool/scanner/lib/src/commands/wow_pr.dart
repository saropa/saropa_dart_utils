/// `saropa_scan pr-description`: PR body and changelog text for a migration.
library;

import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:path/path.dart' as p;

import '../runner_api.dart';
import '../wow/impact.dart';
import '../wow/pr_description.dart';
import 'wow_support.dart';
import '../json_access.dart';
import '../state_dir.dart';

/// Files recorded by the newest fix run's undo manifest that is not undone,
/// or null when there is none. Returns (runId, files).
({String runId, Set<String> files})? latestFixManifest(String root) {
  final Directory undo = Directory(p.join(root, stateDirName, 'undo'));
  if (!undo.existsSync()) return null;
  final List<Directory> runs = undo.listSync().whereType<Directory>().toList()
    ..sort((Directory a, Directory b) => a.path.compareTo(b.path));
  for (final Directory d in runs.reversed) {
    final File m = File(p.join(d.path, 'manifest.json'));
    if (!m.existsSync() ||
        FileSystemEntity.isLinkSync(m.path) ||
        m.lengthSync() > 4 << 20) continue;
    try {
      final Object? j = jsonDecode(m.readAsStringSync());
      if (j is! Map<String, dynamic>) continue;
      if (j['undone'] == true) return null; // the newest run was rolled back
      final Object? files = j['files'];
      if (files is! List) continue;
      return (
        runId: '${j['runId'] ?? p.basename(d.path)}',
        files: <String>{
          for (final Object? e in files)
            if (e is Map && e['path'] is String)
              // WHY: typed reader (json_access) instead of a raw literal-key cast; wrong/missing key -> FormatException, not TypeError.
              (jsonReq<String>(e, 'path')).replaceAll(r'\', '/'),
        },
      );
    } on Object {
      continue;
    }
  }
  return null;
}

String _pubspecVersion(String root) {
  final File f = File(p.join(root, 'pubspec.yaml'));
  if (!f.existsSync()) return 'Unreleased';
  final RegExpMatch? m = RegExp(
    r'^version:\s*([^\s#]+)',
    multiLine: true,
  ).firstMatch(f.readAsStringSync());
  return m?.group(1) ?? 'Unreleased';
}

/// `saropa_scan pr-description [--output f.md] [--changelog]`.
class PrDescriptionCommand implements SubcommandRunner {
  @override
  String get name => 'pr-description';
  @override
  String get description =>
      'Write a PR description (and changelog entry) from the last scan and fix run';

  @override
  void configure(ArgParser parser) {
    parser
      ..addFlag('help', abbr: 'h', negatable: false)
      ..addFlag(
        'json',
        negatable: false,
        help: 'Print a JSON document instead of Markdown',
      )
      ..addFlag(
        'changelog',
        negatable: false,
        help: 'Also produce a changelog entry',
      )
      ..addOption(
        'output',
        abbr: 'o',
        help: 'Write the Markdown to this file instead of printing it',
      )
      ..addOption(
        'from-findings',
        help: 'Use this findings JSON instead of .saropa/scan/last_run.json',
      )
      ..addOption(
        'lib-version',
        help: 'saropa_dart_utils version to mention in the title',
      )
      ..addOption(
        'version',
        help: 'Changelog version heading (default: pubspec version)',
      )
      ..addOption('date', help: 'Changelog date (default: today, YYYY-MM-DD)');
    addRootOption(parser);
  }

  @override
  Future<int> run(ArgResults args, RunContext c) async {
    final String root = rootOf(args, c);
    final String? from = args['from-findings'] as String?;
    final List<Map<String, dynamic>>? source = from != null
        ? parseFindingsText(File(from).readAsStringSync())
        : lastRunFindings(root);
    if (source == null) {
      c.err.writeln(
        'No findings to describe: run `saropa_scan scan` (then `saropa_scan fix`) first, or pass --from-findings.',
      );
      return 2;
    }
    final ({String runId, Set<String> files})? manifest = latestFixManifest(
      root,
    );
    List<Map<String, dynamic>> applied = <Map<String, dynamic>>[
      for (final Map<String, dynamic> f in source)
        if (f['fix'] != null &&
            ((jsonReq<Map>(f, 'fix')['edits'] as List?)?.isNotEmpty ?? false))
          f,
    ];
    String basis;
    if (manifest != null) {
      applied = <Map<String, dynamic>>[
        for (final Map<String, dynamic> f in applied)
          if (manifest.files.contains('${f['file']}'.replaceAll(r'\', '/'))) f,
      ];
      basis = 'fix run ${manifest.runId}';
    } else {
      basis = 'all fixable findings of the last scan (no fix run recorded)';
      c.err.writeln(
        'warning: no fix run found under .saropa/scan/undo; describing every fixable finding from the last scan.',
      );
    }
    if (applied.isEmpty) {
      c.err.writeln(
        'Nothing to describe: no fixable findings${manifest == null ? '' : ' in the files changed by the last fix run'}.',
      );
      return 1;
    }
    final String body = buildPrDescription(
      applied,
      libVersion: args['lib-version'] as String?,
    );
    final String date = (args['date'] as String?) ??
        DateTime.now().toIso8601String().substring(0, 10);
    final String? changelog = args['changelog'] == true
        ? buildChangelogEntry(
            applied,
            version: (args['version'] as String?) ?? _pubspecVersion(root),
            date: date,
          )
        : null;
    final String markdown = changelog == null
        ? body
        : '$body\n---\n\n### Changelog entry\n\n$changelog';

    final String? out = args['output'] as String?;
    if (out != null) writeText(userOutput(root, out), markdown);
    if (args['json'] == true) {
      c.out.writeln(
        prettyJson.convert(<String, dynamic>{
          'version': 1,
          'basis': basis,
          'applied': applied.length,
          'impact': totalImpact(applied).toJson(),
          'markdown': body,
          if (changelog != null) 'changelog': changelog,
          if (out != null) 'output': userOutput(root, out),
        }),
      );
    } else if (out != null) {
      c.out.writeln(
        'PR description for ${applied.length} change(s) ($basis) written to ${userOutput(root, out)}',
      );
    } else {
      c.out.write(markdown);
    }
    return 0;
  }
}
