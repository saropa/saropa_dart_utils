/// Interface implemented by optional subcommands (`fix`, `dupes`).
///
/// A workstream exposes a top-level factory in its own file:
///   lib/src/fix/fix_runner.dart    -> `SubcommandRunner createFixRunner()`
///   lib/src/clones/clone_runner.dart -> `SubcommandRunner createDupesRunner()`
/// and `lib/src/runner_wiring.dart` registers them.
library;

import 'package:args/args.dart';

import 'catalog/catalog.dart';
import 'config.dart';
import 'models.dart';
import 'progress.dart';

/// Shared state handed to every subcommand.
class RunContext {
  RunContext({
    required this.root,
    required this.config,
    required this.catalog,
    required this.out,
    required this.err,
    ProgressReporter? progress,
    this.cancel,
    this.jobs,
    this.useCache = true,
    this.useGitignore = true,
    this.maxFileBytes = 4 * 1024 * 1024,
    this.cliExcludes = const <String>[],
  }) : progress = progress ?? ProgressReporter.none();

  /// Project root (directory holding saropa_scan.yaml / pubspec.yaml).
  final String root;
  final ScanConfig config;
  final List<CatalogEntry> catalog;
  final StringSink out;
  final StringSink err;

  /// Progress sink (`--progress`); silent by default.
  final ProgressReporter progress;

  /// Set when SIGINT/SIGTERM arrived; runners should stop promptly.
  final CancelToken? cancel;

  /// `--jobs` (null = cores - 1).
  final int? jobs;
  final bool useCache;
  final bool useGitignore;

  /// `--max-file-bytes`: source files larger than this are skipped ("skipped: too large").
  final int maxFileBytes;

  /// Globs given on the command line (`--exclude`, `--exclude-from`), kept
  /// separate from [config] so a command that re-loads another project's
  /// config (`--root`) can re-apply exactly these, even when the same glob
  /// also appears in a config file.
  final List<String> cliExcludes;
}

/// A CLI subcommand.
abstract class SubcommandRunner {
  String get name;
  String get description;

  /// Add this command's flags to [parser].
  void configure(ArgParser parser);

  /// Run and return the process exit code (0 clean, 1 findings, 2 error).
  Future<int> run(ArgResults args, RunContext context);
}

/// Placeholder used when a workstream's runner is not present.
class MissingRunner implements SubcommandRunner {
  MissingRunner(this.name, this.owner);

  @override
  final String name;
  final String owner;

  @override
  String get description => '(not available in this build: $owner)';

  @override
  void configure(ArgParser parser) {
    parser.addFlag('help', abbr: 'h', negatable: false);
  }

  @override
  Future<int> run(ArgResults args, RunContext context) async {
    context.err.writeln(
      'saropa_scan $name is not available in this build ($owner has not provided it).',
    );
    return 2;
  }
}

/// Convenience type for findings lists produced by runners.
typedef FindingList = List<Finding>;
