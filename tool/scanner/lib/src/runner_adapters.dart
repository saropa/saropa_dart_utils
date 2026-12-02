/// Adapters that expose the fixer and the clone finder as CLI subcommands.
library;

import 'dart:io';

import 'package:args/args.dart';
import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

import 'config.dart';
import 'fix/fix_runner.dart';
import 'fix/journal.dart' show restoreJournal;
import 'json_access.dart';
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
    if (doc is YamlMap) {
      // jsonOpt: null when `provenance` is absent or not a map.
      final Map<dynamic, dynamic>? prov = jsonOpt<Map<dynamic, dynamic>>(
        doc,
        'provenance',
      );
      if (prov != null) return prov;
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
      ..addOption(
        'safety',
        defaultsTo: 'safe',
        allowed: <String>['safe', 'review'],
        help: 'Highest risk level of fixes to apply',
      )
      ..addFlag(
        'dry-run',
        negatable: false,
        help: 'Print the diff, change nothing',
      )
      ..addMultiOption('rule', help: 'Only fix these rule ids')
      ..addOption(
        'limit',
        help: 'Apply at most N fixes in this run (the rest stay as findings)',
      )
      ..addOption(
        'low-priority',
        allowed: <String>['skip', 'low', 'normal'],
        help: 'How to treat tests/examples/tooling (default from config)',
      )
      ..addFlag(
        'fail-on-unfixed',
        negatable: false,
        help:
            'Exit 1 when findings remain unfixed after this run (default: exit 0 '
            'whenever the run itself succeeded, whether or not it applied anything)',
      )
      ..addFlag(
        'undo',
        negatable: false,
        help: 'Undo the most recent fix run (or the one named by --run-id)',
      )
      ..addOption('run-id', help: 'Run id for --undo');
    ProvenanceConfig.addFlags(parser);
  }

  @override
  Future<int> run(ArgResults args, RunContext c) async {
    if (args['undo'] == true) {
      try {
        restoreJournal(c.root, runId: args.option('run-id'));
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
        c.err.writeln(
          '--limit needs a non-negative number, got "${args['limit']}"',
        );
        return 2;
      }
    }
    final ProvenanceConfig prov = ProvenanceConfig.fromArgs(
      args,
      ProvenanceConfig.fromMap(_provenanceYaml(c.root)),
    );
    final ScanConfig config = args['low-priority'] == null
        ? c.config
        : c.config.copyWith(lowPriorityMode: args.option('low-priority')!);
    final target = args.rest.isNotEmpty
        ? p.normalize(p.absolute(args.rest.first))
        : c.root;
    final bool dryRun = args['dry-run'] == true;
    final String safety = args.option('safety')!;
    final Set<String>? rules = (args.multiOption('rule')).isEmpty
        ? null
        : (args.multiOption('rule')).toSet();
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
        'files': scan.filesScanned,
      });
      return scan.cancelReason == 'SIGINT' ? 130 : 143;
    }
    c.progress.beginPhase('apply', total: 1);

    // Digest of the catalog that produced the findings (not of a directory
    // that may not exist, e.g. the embedded catalog of a compiled exe).
    final String catalogHash = catalogDigestOfEntries(c.catalog);
    final bool multiStep =
        prov.git.enabled && prov.git.commitPer != CommitPer.run;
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
            ? () async => (await scanOnce())
                .findings
                .map((Finding f) => f.toJson())
                .toList()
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
        if (k.reason.startsWith('unsafe path') ||
            k.reason.startsWith('path outside root')) {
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
      how =
          ' Committed in $commits commit(s)${rep.branch == null ? '' : ' on ${rep.branch}'}. '
          'Undo with: saropa_scan revert --run ${rep.sessionId}';
    } else {
      how = ' Undo with: saropa_scan fix --undo'
          '${runIds.length == 1 ? ' --run-id ${runIds.single}' : ''}';
    }
    c.out.writeln(
      '${dryRun ? 'Would apply' : 'Applied'} ${rep.applied} fix(es) in '
      '${changed.length} file(s); $skipped skipped.$how',
    );
    c.progress.advance('apply', 1, 1, force: true);
    c.progress.done(<String, dynamic>{
      'files': scan.filesScanned,
      'cached': scan.cachedFiles,
      'applied': rep.applied,
      'changedFiles': changed.length,
      'skipped': skipped,
      'dryRun': dryRun,
    });
    // Exit codes: 0 = applied, or nothing to do (default, backwards compatible);
    // 1 only with --fail-on-unfixed and findings remain; 2 = error; 130/143 = signal.
    if (args['fail-on-unfixed'] == true && scan.findings.length > rep.applied)
      return 1;
    return 0;
  }
}
