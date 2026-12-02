/// `saropa_scan tests` (test delta, duplicate tests) and `saropa_scan upstream` (pack generator).
/// Report only: no command here deletes or rewrites a project file.
library;

import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

import '../cli.dart' show findProjectRoot;
import '../json_access.dart';
import '../models.dart';
import '../runner_api.dart';
import '../tests_delta/delta.dart';
import '../tests_delta/dup_tests.dart';
import '../tests_delta/upstream.dart';
import '../tests_delta/util_index.dart';
import '../state_dir.dart';

const JsonEncoder _pretty = JsonEncoder.withIndent('  ');

String _resolveRoot(ArgResults args, RunContext c) {
  final given =
      (args['root'] as String?) ??
      (args.rest.isNotEmpty ? args.rest.first : null);
  if (given == null) return c.root;
  final abs = p.normalize(p.absolute(given));
  return Directory(abs).existsSync() ? findProjectRoot(abs) : abs;
}

Future<UtilTestsIndex> _loadIndex(ArgResults args) async {
  final f = args['util-index'] as String?;
  if (f != null)
    return UtilTestsIndex.fromJson(
      jsonDecode(File(f).readAsStringSync()) as Map<String, dynamic>,
    );
  return UtilTestsIndex.loadShipped();
}

List<Finding>? _loadFindings(
  ArgResults args,
  String root,
  RunContext c, {
  bool required = false,
}) {
  var path = args['findings'] as String?;
  if (path == null) {
    final last = p.join(root, '.saropa_scan', 'last_run.json');
    if (stateFileExists(root, 'last_run.json')) path = last;
  }
  if (path == null || !File(path).existsSync()) {
    if (required || args['findings'] != null)
      c.err.writeln(
        'Findings file not found${path == null ? '' : ': $path'} (pass --findings f.json from `saropa_scan scan --format json`).',
      );
    return null;
  }
  try {
    return readFindings(File(path).readAsStringSync());
  } on Object catch (e) {
    c.err.writeln('Cannot read findings from $path: $e');
    return null;
  }
}

void _commonFlags(ArgParser parser) => parser
  ..addFlag('help', abbr: 'h', negatable: false)
  ..addFlag('json', negatable: false, help: 'Machine-readable JSON output')
  ..addOption(
    'root',
    help: 'Project root (default: nearest folder with pubspec.yaml)',
  )
  ..addOption(
    'findings',
    help: 'Findings JSON from `saropa_scan scan --format json` (default: .saropa_scan/last_run.json)',
  )
  ..addOption(
    'util-index',
    help: 'Override the shipped util tests index (util_tests_index.json)',
  );

class TestsCommand implements SubcommandRunner {
  @override
  String get name => 'tests';
  @override
  String get description =>
      'Classify project tests against proposed replacements: tests [path] --findings f.json [--json] [--duplicates]';

  @override
  void configure(ArgParser parser) {
    _commonFlags(parser);
    parser
      ..addOption('out', help: 'Directory to write tests_delta.json into')
      ..addOption(
        'tests',
        defaultsTo: 'report',
        allowed: <String>['report', 'retarget', 'delete'],
        help: 'Only `report` is implemented; deletion and retargeting are not.',
      )
      ..addFlag(
        'duplicates',
        negatable: false,
        help: 'Also detect copy-pasted tests that could be table-driven (info, review-only)',
      );
  }

  @override
  Future<int> run(ArgResults args, RunContext c) async {
    if (args['tests'] != 'report') {
      c.err.writeln(
        'saropa_scan tests --tests ${args['tests']} is not implemented: this tool never deletes or rewrites tests (use the default `report`).',
      );
      return 2;
    }
    final root = _resolveRoot(args, c);
    final json = args['json'] == true;
    final dups = args['duplicates'] == true;
    final findings = _loadFindings(args, root, c);
    if (args['findings'] != null && findings == null) return 2;
    final index = await _loadIndex(args);
    final result = analyzeTests(
      root: root,
      findings: findings ?? <Finding>[],
      catalog: c.catalog,
      index: index,
    );
    final dupFindings = dups ? await findDuplicateTests(root) : <Finding>[];
    final doc = result.toJson(
      duplicates: <Map<String, dynamic>>[
        for (final f in dupFindings) f.toJson(),
      ],
    );
    final outDir = args['out'] as String?;
    if (outDir != null) {
      Directory(outDir).createSync(recursive: true);
      File(p.join(outDir, 'tests_delta.json'))
          .writeAsStringSync('${_pretty.convert(doc)}\n');
    }
    if (json) {
      c.out.writeln(_pretty.convert(doc));
    } else {
      if (findings == null) {
        c.out.writeln(
          '${result.testsFound} project test(s) found. Pass --findings f.json to classify them against replacements.',
        );
      } else {
        c.out.write(result.summary());
      }
      if (dups) {
        c.out.writeln('');
        c.out.writeln(
          'Tests (low priority, info): ${dupFindings.length} duplicate-test cluster(s).',
        );
        for (final f in dupFindings) {
          c.out.writeln('  ${f.file}:${f.range.startLine}  ${f.message}');
        }
      }
      if (outDir != null)
        c.out.writeln('Wrote ${p.join(outDir, 'tests_delta.json')}');
    }
    return result.total('behaviour-diff') > 0 ? 1 : 0;
  }
}

class UpstreamCommand implements SubcommandRunner {
  @override
  String get name => 'upstream';
  @override
  String get description =>
      'Generate an upstream test pack for saropa_dart_utils (opt-in, scrubbed, never posted): upstream [util-id|hash] --out dir';

  @override
  void configure(ArgParser parser) {
    _commonFlags(parser);
    parser
      ..addOption(
        'out',
        help: 'Output directory (default <root>/.saropa_scan/upstream)',
      )
      ..addFlag(
        'force',
        negatable: false,
        help: 'Overwrite existing files in --out',
      )
      ..addFlag(
        'consent',
        negatable: false,
        help: 'Confirm the cases may be shared (alternative to `upstream.enabled: true` in the user-level config; the repository saropa_scan.yaml is ignored)',
      );
  }

  /// Consent comes ONLY from `--consent` or the user-level config
  /// (`~/.config/saropa_scan/config.yaml`, `%APPDATA%\saropa_scan\config.yaml`), never from
  /// the scanned repository's own `saropa_scan.yaml` (attacker-controlled).
  bool _enabled([Map<String, String>? env, String? configDirOverride]) {
    try {
      final e = env ?? Platform.environment;
      final dir =
          configDirOverride ??
          (Platform.isWindows
              ? (e['APPDATA'] == null
                    ? null
                    : p.join(e['APPDATA']!, 'saropa_scan'))
              : (e['XDG_CONFIG_HOME'] != null &&
                        e['XDG_CONFIG_HOME']!.isNotEmpty
                    ? p.join(e['XDG_CONFIG_HOME']!, 'saropa_scan')
                    : (e['HOME'] == null
                          ? null
                          : p.join(e['HOME']!, '.config', 'saropa_scan'))));
      if (dir == null) return false;
      final f = File(p.join(dir, 'config.yaml'));
      if (!f.existsSync() || f.lengthSync() > 1024 * 1024) return false;
      final y = loadYaml(f.readAsStringSync());
      if (y is! YamlMap) return false;
      // jsonOpt: absent/wrong-typed `upstream` means disabled, as before.
      final upstream = jsonOpt<YamlMap>(y, 'upstream');
      return upstream != null && jsonOpt<Object>(upstream, 'enabled') == true;
    } on Object {
      return false;
    }
  }

  @override
  Future<int> run(ArgResults args, RunContext c) async {
    final root = p.normalize(p.absolute((args['root'] as String?) ?? c.root));
    if (!(args['consent'] == true || _enabled())) {
      c.err.writeln(
        'upstream is opt-in: it exports user-authored test content. Set `upstream: {enabled: true}` in saropa_scan.yaml '
        'or pass --consent to confirm the cases may be shared. Nothing was generated.',
      );
      return 2;
    }
    final findings = _loadFindings(args, root, c, required: true);
    if (findings == null) return 2;
    final index = await _loadIndex(args);
    final result = analyzeTests(
      root: root,
      findings: findings,
      catalog: c.catalog,
      index: index,
    );
    final words = <String>[
      p.basename(root),
      if (File(p.join(root, 'pubspec.yaml')).existsSync())
        RegExp(r'^name:\s*(\S+)', multiLine: true)
                .firstMatch(
                  File(p.join(root, 'pubspec.yaml')).readAsStringSync(),
                )
                ?.group(1) ??
            '',
    ];
    final scrub = Scrubber(words);
    final cands = collectCandidates(
      result,
      scrubber: scrub,
      only: args.rest.toSet(),
    );
    final pack = buildPack(cands);
    // Final gate: no project name may appear in any generated file.
    for (final e in pack.entries.toList()) {
      if (scrub.mentionsProject(e.value)) {
        pack.remove(e.key);
        c.err.writeln(
          'Dropped ${e.key}: still mentions a project name after scrubbing.',
        );
      }
    }
    final out =
        (args['out'] as String?) ?? p.join(root, '.saropa_scan', 'upstream');
    for (final k in pack.keys) {
      if (p.isAbsolute(k) ||
          p.split(k).contains('..') ||
          !p.isWithin(out, p.join(out, k))) {
        c.err.writeln('Refusing unsafe pack path "$k". Nothing was written.');
        return 2;
      }
    }
    if (args['force'] != true) {
      final clash = <String>[
        for (final k in pack.keys)
          if (FileSystemEntity.typeSync(p.join(out, k)) !=
              FileSystemEntityType.notFound)
            k,
      ];
      if (clash.isNotEmpty) {
        c.err.writeln(
          'Refusing to overwrite existing files in $out (${clash.take(3).join(', ')}${clash.length > 3 ? ', ...' : ''}); use --force. Nothing was written.',
        );
        return 2;
      }
    }
    final inState = p.isWithin(
      p.join(root, '.saropa_scan'),
      p.normalize(p.absolute(out)),
    );
    if (inState && !stateUsable(root, 'upstream')) {
      c.err.writeln(
        'Refusing to write through a symlinked .saropa_scan. Nothing was written.',
      );
      return 2;
    }
    for (final e in pack.entries) {
      final f = File(p.join(out, e.key));
      f.parent.createSync(recursive: true);
      if (FileSystemEntity.isLinkSync(f.path)) f.deleteSync();
      f.writeAsStringSync(e.value);
    }
    final summary = <String, dynamic>{
      'out': out,
      'candidates': <dynamic>[
        for (final k in cands)
          <String, dynamic>{
            'util': k.utilId,
            'cases': k.cases.length,
            'dropped': k.dropped,
          },
      ],
      'files': pack.keys.toList()..sort(),
    };
    if (args['json'] == true) {
      c.out.writeln(_pretty.convert(summary));
    } else if (cands.isEmpty) {
      c.out.writeln('No upstream-candidate tests found; nothing generated.');
    } else {
      c.out.writeln(
        'Upstream pack written to $out (${pack.length} files, never posted):',
      );
      for (final k in cands) {
        c.out.writeln(
          '  ${k.utilId}: ${k.cases.length} case(s), ${k.dropped} dropped by scrubber',
        );
      }
      c.out.writeln(
        'Review the files, then submit yourself (see ISSUE.md for the prefilled gh command).',
      );
    }
    return 0;
  }
}
