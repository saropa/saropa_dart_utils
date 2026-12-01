/// Adapters that expose the fixer and the clone finder as CLI subcommands.
library;

import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

import 'catalog/catalog.dart';
import 'clones/clone_runner.dart';
import 'config.dart';
import 'discovery.dart';
import 'fix/fix_runner.dart';
import 'fix/journal.dart' show restoreJournal;
import 'models.dart';
import 'provenance/provenance.dart';
import 'report/report.dart';
import 'runner_api.dart';
import 'scan.dart';

/// Reads the `provenance:` map of `<root>/saropa_scan.yaml` (null when absent
/// or unreadable).
Map<dynamic, dynamic>? _provenanceYaml(String root) {
  try {
    final File f = File(p.join(root, 'saropa_scan.yaml'));
    if (!f.existsSync()) return null;
    final Object? doc = loadYaml(f.readAsStringSync());
    if (doc is YamlMap && doc['provenance'] is Map) {
      return doc['provenance'] as Map<dynamic, dynamic>;
    }
  } on Object {
    // A broken config file is reported by the scan itself.
  }
  return null;
}

/// `saropa_scan fix [path] [--safety safe|review] [--dry-run] [--rule id] [--limit N]
/// [--comment off|brief|full] [--commit-per rule|cluster|run] [--branch auto|name]
/// [--sign auto|always|never] [--allow-dirty] [--no-git] [--undo [--run-id id]]`.
class FixCommand implements SubcommandRunner {
  @override
  String get name => 'fix';
  @override
  String get description =>
      'Replace code with saropa_dart_utils equivalents (undoable; optional git commits)';

  @override
  void configure(ArgParser parser) {
    parser
      ..addFlag('help', abbr: 'h', negatable: false)
      ..addOption('safety',
          defaultsTo: 'safe',
          allowed: <String>['safe', 'review'],
          help: 'Highest risk level of fixes to apply')
      ..addFlag('dry-run',
          negatable: false, help: 'Print the diff, change nothing')
      ..addMultiOption('rule', help: 'Only fix these rule ids')
      ..addOption('limit',
          help: 'Apply at most N fixes in this run (the rest stay as findings)')
      ..addOption('low-priority',
          allowed: <String>['skip', 'low', 'normal'],
          help: 'How to treat tests/examples/tooling (default from config)')
      ..addFlag('undo',
          negatable: false,
          help: 'Undo the most recent fix run (or the one named by --run-id)')
      ..addOption('run-id', help: 'Run id for --undo');
    ProvenanceConfig.addFlags(parser);
  }

  @override
  Future<int> run(ArgResults args, RunContext c) async {
    if (args['undo'] == true) {
      try {
        restoreJournal(c.root, runId: args['run-id'] as String?);
        c.out.writeln('Undone.');
        return 0;
      } on Object catch (e) {
        c.err.writeln('Undo failed: $e');
        return 2;
      }
    }
    int? limit;
    if (args['limit'] != null) {
      limit = int.tryParse('${args['limit']}');
      if (limit == null || limit < 0) {
        c.err.writeln('--limit needs a non-negative number, got "${args['limit']}"');
        return 2;
      }
    }
    final ProvenanceConfig prov =
        ProvenanceConfig.fromArgs(args, ProvenanceConfig.fromMap(_provenanceYaml(c.root)));
    final ScanConfig config = args['low-priority'] == null
        ? c.config
        : c.config.copyWith(lowPriorityMode: args['low-priority'] as String);
    final target = args.rest.isNotEmpty
        ? p.normalize(p.absolute(args.rest.first))
        : c.root;
    final bool dryRun = args['dry-run'] == true;
    final String safety = args['safety'] as String;
    final Set<String>? rules = (args['rule'] as List<String>).isEmpty
        ? null
        : (args['rule'] as List<String>).toSet();
    c.progress.start(<String>['discover', 'scan', 'apply']);

    Future<ScanResult> scanOnce() => runScanAsync(
          ScanOptions(
            root: c.root,
            paths: target == p.normalize(c.root)
                ? const <String>[]
                : <String>[target],
            config: config,
            jobs: c.jobs,
            useCache: c.useCache,
            useGitignore: c.useGitignore,
            progress: c.progress,
            cancel: c.cancel,
          ),
          c.catalog,
        );

    final ScanResult scan;
    try {
      scan = await scanOnce();
    } on Object catch (e) {
      c.progress.error('$e');
      rethrow;
    }
    if (scan.cancelled) {
      c.progress.done(<String, dynamic>{
        'cancelled': true,
        'signal': scan.cancelReason,
        'files': scan.filesScanned
      });
      return scan.cancelReason == 'SIGINT' ? 130 : 143;
    }
    c.progress.beginPhase('apply', total: 1);

    String catalogHash = 'sha256:unknown';
    try {
      catalogHash = catalogDigest(await defaultCatalogDir());
    } on Object {
      // Provenance still works, the catalog digest is just not recorded.
    }
    final bool multiStep = prov.git.enabled && prov.git.commitPer != CommitPer.run;
    final ProvenanceFixReport rep;
    try {
      rep = await runFixWithProvenance(
        root: c.root,
        findings: scan.findings.map((Finding f) => f.toJson()).toList(),
        config: prov,
        tool: ToolContext(toolVersion: toolVersion, catalogHash: catalogHash),
        maxSafety: safety,
        rules: rules,
        dryRun: dryRun,
        limit: limit,
        rescan: multiStep
            ? () async => (await scanOnce()).findings.map((Finding f) => f.toJson()).toList()
            : null,
        onWarning: (String w) => c.err.writeln('warning: $w'),
      );
    } on GitProvenanceError catch (e) {
      c.progress.error('$e');
      c.err.writeln(e);
      return 2;
    }

    int skipped = 0;
    final List<String> changed = <String>[];
    final List<String> runIds = <String>[];
    for (final StepReport s in rep.steps) {
      final FixResult r = s.fix;
      if (dryRun) c.out.write(r.diff);
      skipped += r.skipped.length;
      changed.addAll(r.changedFiles.where((String f) => !changed.contains(f)));
      if (r.runId != null) runIds.add(r.runId!);
      for (final SkippedFix k in r.skipped) {
        if (k.reason.startsWith('unsafe path') || k.reason.startsWith('path outside root')) {
          c.err.writeln('warning: skipped ${k.file}: ${k.reason}');
        }
      }
      for (final String w in r.warnings) {
        c.err.writeln('warning: $w');
      }
    }
    final int commits =
        rep.steps.where((StepReport s) => s.commit != null).length;
    final String how;
    if (dryRun || runIds.isEmpty) {
      how = '';
    } else if (commits > 0) {
      how = ' Committed in $commits commit(s)${rep.branch == null ? '' : ' on ${rep.branch}'}. '
          'Undo with: saropa_scan revert --run ${rep.sessionId}';
    } else {
      how = ' Undo with: saropa_scan fix --undo'
          '${runIds.length == 1 ? ' --run-id ${runIds.single}' : ''}';
    }
    c.out.writeln(
        '${dryRun ? 'Would apply' : 'Applied'} ${rep.applied} fix(es) in '
        '${changed.length} file(s); $skipped skipped.$how');
    c.progress.advance('apply', 1, 1, force: true);
    c.progress.done(<String, dynamic>{
      'files': scan.filesScanned,
      'cached': scan.cachedFiles,
      'applied': rep.applied,
      'changedFiles': changed.length,
      'skipped': skipped,
      'dryRun': dryRun,
    });
    return 0;
  }
}

/// `saropa_scan dupes [path] [--min-statements N] [--min-occurrences N] [--similarity X] [--format f]`.
class DupesCommand implements SubcommandRunner {
  @override
  String get name => 'dupes';
  @override
  String get description =>
      'Find repeated code that should become a util';

  @override
  void configure(ArgParser parser) {
    parser
      ..addFlag('help', abbr: 'h', negatable: false)
      ..addOption('min-statements', defaultsTo: '6')
      ..addOption('min-occurrences', defaultsTo: '3')
      ..addOption('similarity', defaultsTo: '0.85')
      ..addFlag('no-complexity-weight',
          negatable: false,
          help: 'Rank clusters by size only (default also weights by code complexity)')
      ..addOption('low-priority',
          allowed: <String>['skip', 'low', 'normal'],
          help: 'How to treat tests/examples (default from config: skipped)')
      ..addOption('format',
          abbr: 'f',
          defaultsTo: 'text',
          allowed: <String>['text', 'json', 'jsonl', 'sarif', 'md', 'html']);
  }

  @override
  Future<int> run(ArgResults args, RunContext c) async {
    final target = args.rest.isNotEmpty
        ? p.normalize(p.absolute(args.rest.first))
        : c.root;
    final cancel = c.cancel;
    final rootN = p.normalize(target);
    final errs = <String>[];
    c.progress.start(<String>['discover', 'extract', 'clones']);
    c.progress.beginPhase('discover');
    final dupeExcludes = <String>[
      ...defaultCloneExcludes,
      ...c.config.exclude,
      // Tests/examples are repetitive by nature; don't cluster them unless asked.
      if ((args['low-priority'] as String? ?? c.config.lowPriorityMode) != 'normal')
        ...c.config.lowPriority,
    ];
    final files = walkDartFiles(
      root: rootN,
      starts: <String>[rootN],
      excludes: GlobSet(dupeExcludes),
      useGitignore: c.useGitignore,
      errors: errs,
    );
    c.progress.advance('discover', files.length, files.length, force: true);
    final List<Map<String, dynamic>> raw;
    try {
      raw = await CloneRunner(jobs: c.jobs).run(
        root: target,
        files: files,
        onProgress: (phase, done, total, file) =>
            c.progress.advance(phase, done, total, file: file),
        isCancelled: () => cancel?.isCancelled ?? false,
        minStatements: int.parse(args['min-statements'] as String),
        minOccurrences: int.parse(args['min-occurrences'] as String),
        similarity: double.parse(args['similarity'] as String),
        complexityWeight: args['no-complexity-weight'] != true,
      );
    } on Object catch (e) {
      c.progress.error('$e');
      rethrow;
    }
    if (cancel?.isCancelled ?? false) {
      c.progress.done(<String, dynamic>{
        'cancelled': true,
        'signal': cancel!.reason,
        'files': files.length
      });
      return cancel.reason == 'SIGINT' ? 130 : 143;
    }
    final findings = raw
        .map((m) =>
            Finding.fromJson(jsonDecode(jsonEncode(m)) as Map<String, dynamic>))
        .toList();
    c.out.write(render(args['format'] as String, findings, root: target));
    ProjectLog(c.root).record(
      command: 'dupes',
      findings: findings,
      filesScanned: 0,
      exitCode: findings.isEmpty ? 0 : 1,
      elapsed: Duration.zero,
    );
    c.progress.done(
        <String, dynamic>{'files': files.length, 'findings': findings.length});
    return findings.isEmpty ? 0 : 1;
  }
}
