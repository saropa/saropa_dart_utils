/// `saropa_scan dupes`: finds repeated code that should become a util.
///
/// Replaces the adapter in runner_adapters.dart: documented options,
/// `--no-log` (read-only run), a real `filesScanned`, `--min-confidence` and
/// `--fail-on` parity with `scan`.
library;

import 'dart:convert';

import 'package:args/args.dart';
import 'package:path/path.dart' as p;

import 'clones/clone_runner.dart';
import 'discovery.dart';
import 'models.dart';
import 'pipeline.dart' show exitCodeFor;
import 'progress.dart' show ProgressMode;
import 'report/report.dart';
import 'runner_api.dart';

class CoreDupesCommand implements SubcommandRunner {
  @override
  String get name => 'dupes';

  @override
  String get description => 'Find repeated code that should become a shared util';

  @override
  void configure(ArgParser parser) {
    parser
      ..addFlag('help', abbr: 'h', negatable: false)
      ..addOption('min-statements',
          defaultsTo: '6', help: 'Smallest repeated block to report, in statements (integer >= 1)')
      ..addOption('min-occurrences',
          defaultsTo: '3', help: 'Report a block only when it appears at least this many times (integer >= 2)')
      ..addOption('similarity',
          defaultsTo: '0.85', help: 'How alike two blocks must be to count as repeats, 0-1 (1 = identical after normalising)')
      ..addOption('min-confidence', help: 'Hide findings below this confidence, 0-1 (default: show all)')
      ..addOption('fail-on',
          allowed: <String>['info', 'warning', 'none'], help: 'Severity that makes the exit code 1 (default: config failOn)')
      ..addOption('format',
          abbr: 'f',
          defaultsTo: 'text',
          help: 'Output format',
          allowed: <String>['text', 'json', 'jsonl', 'sarif', 'md', 'html'])
      ..addFlag('no-complexity-weight',
          negatable: false,
          help: 'Rank clusters by size only (default also weights by code complexity)')
      ..addOption('low-priority',
          allowed: <String>['skip', 'low', 'normal'],
          help: 'How to treat tests/examples/tooling (default: left out of clusters; normal includes them)')
      ..addOption('catalog-dir', hide: true, help: 'Accepted for parity with scan; dupes does not use the catalog')
      ..addFlag('no-log', negatable: false, help: 'Do not write .saropa_scan/ (leave the scanned directory untouched)');
  }

  @override
  Future<int> run(ArgResults args, RunContext c) async {
    final target = args.rest.isNotEmpty ? p.normalize(p.absolute(args.rest.first)) : c.root;
    final cancel = c.cancel;
    final ms = int.tryParse(args['min-statements'] as String);
    final mo = int.tryParse(args['min-occurrences'] as String);
    final sim = double.tryParse(args['similarity'] as String);
    final minConf = args['min-confidence'] == null ? null : double.tryParse(args['min-confidence'] as String);
    if (ms == null || ms < 1) throw const FormatException('--min-statements must be an integer >= 1');
    if (mo == null || mo < 2) throw const FormatException('--min-occurrences must be an integer >= 2');
    if (sim == null || sim < 0 || sim > 1) throw const FormatException('--similarity must be a number between 0 and 1');
    if (args['min-confidence'] != null && (minConf == null || minConf < 0 || minConf > 1)) {
      throw const FormatException('--min-confidence must be a number between 0 and 1');
    }
    final sw = Stopwatch()..start();
    final errs = <String>[];
    c.progress.start(<String>['discover', 'extract', 'clones']);
    c.progress.beginPhase('discover');
    final lowMode = (args['low-priority'] as String?) ?? c.config.lowPriorityMode;
    final excludes = <String>[
      ...defaultCloneExcludes,
      ...c.config.exclude,
      // Tests/examples are repetitive by nature; don't cluster them unless asked.
      if (lowMode != 'normal') ...c.config.lowPriority,
    ];
    final files = walkDartFiles(
      root: target,
      starts: <String>[target],
      excludes: GlobSet(excludes),
      useGitignore: c.useGitignore,
      errors: errs,
    );
    c.progress.advance('discover', files.length, files.length, force: true);
    final List<Map<String, dynamic>> raw;
    try {
      raw = await CloneRunner(jobs: c.jobs).run(
        root: target,
        files: files,
        onProgress: (phase, done, total, file) => c.progress.advance(phase, done, total, file: file),
        isCancelled: () => cancel?.isCancelled ?? false,
        minStatements: ms,
        minOccurrences: mo,
        similarity: sim,
        complexityWeight: args['no-complexity-weight'] != true,
      );
    } on Object catch (e) {
      c.progress.error('$e');
      rethrow;
    }
    if (cancel?.isCancelled ?? false) {
      c.progress.done(<String, dynamic>{'cancelled': true, 'signal': cancel!.reason, 'files': files.length});
      return cancel.reason == 'SIGINT' ? 130 : 143;
    }
    var findings = raw.map((m) => Finding.fromJson(jsonDecode(jsonEncode(m)) as Map<String, dynamic>)).toList();
    if (minConf != null) findings = findings.where((f) => f.confidence >= minConf).toList();
    for (final e in errs) {
      c.err.writeln('warning: $e');
    }
    final format = args['format'] as String;
    c.out.write(render(format, findings, root: target, filesScanned: files.length, textFooter: false));
    // With `--progress jsonl` stderr must stay pure JSON lines; the `done` event carries the totals.
    if (format == 'text' && c.progress.mode != ProgressMode.jsonl) {
      c.err.writeln('${renderFooter(findings, filesScanned: files.length, elapsed: sw.elapsed)}.');
    }
    final failOn = (args['fail-on'] as String?) ?? c.config.failOn;
    final code = exitCodeFor(findings, failOn);
    if (args['no-log'] != true) {
      ProjectLog(c.root).record(
        command: 'dupes',
        findings: findings,
        filesScanned: files.length,
        exitCode: code,
        elapsed: sw.elapsed,
        errors: errs,
      );
    }
    c.progress.done(<String, dynamic>{'files': files.length, 'findings': findings.length, 'hidden': 0, 'exitCode': code});
    return code;
  }
}
