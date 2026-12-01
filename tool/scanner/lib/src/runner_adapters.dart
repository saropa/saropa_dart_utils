/// Adapters that expose WS-C `FixRunner` and WS-B `CloneRunner` as CLI
/// subcommands. Imported only by runner_wiring.dart; if those workstream files
/// are absent, copy runner_wiring_stub.dart.txt over runner_wiring.dart.
library;

import 'dart:convert';

import 'package:args/args.dart';
import 'package:path/path.dart' as p;

import 'clones/clone_runner.dart';
import 'discovery.dart';
import 'fix/fix_runner.dart';
import 'fix/journal.dart' show restoreJournal;
import 'models.dart';
import 'report/report.dart';
import 'runner_api.dart';
import 'scan.dart';

/// `saropa_scan fix [path] [--safety safe|review] [--dry-run] [--rule id] [--undo [runId]]`.
class FixCommand implements SubcommandRunner {
  @override
  String get name => 'fix';
  @override
  String get description => 'Apply catalog fixes (WS-C FixRunner)';

  @override
  void configure(ArgParser parser) {
    parser
      ..addFlag('help', abbr: 'h', negatable: false)
      ..addOption('safety',
          defaultsTo: 'safe', allowed: <String>['safe', 'review'])
      ..addFlag('dry-run',
          negatable: false, help: 'Print the diff, change nothing')
      ..addMultiOption('rule', help: 'Only fix these rule ids')
      ..addFlag('undo',
          negatable: false, help: 'Undo the most recent fix run (or --run-id)')
      ..addOption('run-id', help: 'Run id for --undo');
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
    final target = args.rest.isNotEmpty
        ? p.normalize(p.absolute(args.rest.first))
        : c.root;
    c.progress.start(<String>['discover', 'scan', 'apply']);
    final ScanResult scan;
    try {
      scan = await runScanAsync(
        ScanOptions(
          root: c.root,
          paths: target == p.normalize(c.root)
              ? const <String>[]
              : <String>[target],
          config: c.config,
          jobs: c.jobs,
          useCache: c.useCache,
          useGitignore: c.useGitignore,
          progress: c.progress,
          cancel: c.cancel,
        ),
        c.catalog,
      );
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
    final result = await FixRunner().run(
      root: c.root,
      findings: scan.findings.map((Finding f) => f.toJson()).toList(),
      maxSafety: args['safety'] as String,
      dryRun: args['dry-run'] == true,
      rules: (args['rule'] as List<String>).isEmpty
          ? null
          : (args['rule'] as List<String>).toSet(),
    );
    if (result.dryRun) c.out.write(result.diff);
    c.out.writeln(
        '${result.dryRun ? 'Would apply' : 'Applied'} ${result.appliedCount} fix(es) in '
        '${result.changedFiles.length} file(s); ${result.skipped.length} skipped.'
        '${result.runId == null ? '' : ' Undo with: saropa_scan fix --undo --run-id ${result.runId}'}');
    for (final w in result.warnings) {
      c.err.writeln('warning: $w');
    }
    c.progress.advance('apply', 1, 1, force: true);
    c.progress.done(<String, dynamic>{
      'files': scan.filesScanned,
      'cached': scan.cachedFiles,
      'applied': result.appliedCount,
      'changedFiles': result.changedFiles.length,
      'skipped': result.skipped.length,
      'dryRun': result.dryRun,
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
      'Find repeated code that should become a util (WS-B CloneRunner)';

  @override
  void configure(ArgParser parser) {
    parser
      ..addFlag('help', abbr: 'h', negatable: false)
      ..addOption('min-statements', defaultsTo: '6')
      ..addOption('min-occurrences', defaultsTo: '3')
      ..addOption('similarity', defaultsTo: '0.85')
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
      if (c.config.lowPriorityMode != 'normal') ...c.config.lowPriority,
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
