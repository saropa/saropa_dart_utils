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
import 'clones/finding_builder.dart' show buildFindings;
import 'clones/lib_hint.dart';
import 'clones/noise/noise_stats.dart';
import 'clones/similarity/graph.dart' show formatSweep;
import 'clones/similarity/options.dart';
import 'config.dart';
import 'discovery.dart';
import 'json_access.dart';
import 'libmatch/util_index.dart';
import 'models.dart';
import 'pipeline.dart' show exitCodeFor;
import 'progress.dart' show ProgressMode;
import 'report/report.dart';
import 'runner_api.dart';
import 'state_dir.dart';

/// Builds the clone option set: defaults (or `--preset`) < `dupes:` config
/// section < explicit CLI flags ([args] may be null, e.g. `scan --repeated`).
/// Throws [FormatException] with a usage message on a bad value.
CloneOptions buildCloneOptions(ArgResults? args, ScanConfig config) {
  final cfg = config.dupes;
  String? str(String key) =>
      args != null && args.options.contains(key) ? args.option(key) : null;
  bool flag(String key) =>
      args != null && args.options.contains(key) && args[key] == true;

  int? intOf(String name, String? raw, int min) {
    if (raw == null) return null;
    final v = int.tryParse(raw);
    if (v == null || v < min)
      throw FormatException('--$name must be an integer >= $min, got "$raw"');
    return v;
  }

  double? ratio(String name, String? raw) {
    if (raw == null) return null;
    final v = double.tryParse(raw);
    if (v == null || v < 0 || v > 1)
      throw FormatException(
        '--$name must be a number between 0 and 1, got "$raw"',
      );
    return v;
  }

  int? cfgInt(String key, int min) {
    final v = cfg[key];
    if (v == null) return null;
    if (v is! int || v < min)
      throw FormatException(
        'dupes.$key in saropa_scan.yaml must be an integer >= $min, got "$v"',
      );
    return v;
  }

  double? cfgRatio(String key) {
    final v = cfg[key];
    if (v == null) return null;
    if (v is! num || v < 0 || v > 1)
      throw FormatException(
        'dupes.$key in saropa_scan.yaml must be between 0 and 1, got "$v"',
      );
    return v.toDouble();
  }

  final presetName = str('preset') ??
      // jsonOpt: null unless the YAML value is a String.
      jsonOpt<String>(cfg, 'preset');
  if (presetName != null && !CloneOptions.presetNames.contains(presetName)) {
    throw FormatException(
      'preset must be one of ${CloneOptions.presetNames.join(', ')}, got "$presetName"',
    );
  }
  var o = presetName == null
      ? CloneOptions.defaults()
      : CloneOptions.preset(presetName);
  final uniform = intOf('min-occurrences', str('min-occurrences'), 2) ??
      cfgInt('minOccurrences', 2);
  o = o.copyWith(
    similarity:
        ratio('similarity', str('similarity')) ?? cfgRatio('similarity'),
    minStatements: intOf('min-statements', str('min-statements'), 1) ??
        cfgInt('minStatements', 1),
    minTokens:
        intOf('min-tokens', str('min-tokens'), 0) ?? cfgInt('minTokens', 0),
    maxGap: intOf('max-gap', str('max-gap'), 0) ?? cfgInt('maxGap', 0),
    minOccurrences: uniform,
    minOccurrencesLarge:
        intOf('min-occurrences-large', str('min-occurrences-large'), 2) ??
            cfgInt('minOccurrencesLarge', 2),
    minOccurrencesSmall:
        intOf('min-occurrences-small', str('min-occurrences-small'), 2) ??
            cfgInt('minOccurrencesSmall', 2),
    largeBlockStatements:
        intOf('large-block-statements', str('large-block-statements'), 1) ??
            cfgInt('largeBlockStatements', 1),
    largeBlockTokens:
        intOf('large-block-tokens', str('large-block-tokens'), 1) ??
            cfgInt('largeBlockTokens', 1),
    ignoreLiterals:
        flag('ignore-literals') ? true : jsonOpt<bool>(cfg, 'ignoreLiterals'),
    ignoreIdentifiers: flag('ignore-identifiers') ? true : null,
    ignoreTypes: flag('ignore-types') ? true : null,
    callOrderSignificant: flag('call-order-insensitive') ? false : null,
    crossFileOnly: flag('cross-file-only') ? true : null,
    includeTests: flag('include-tests') ? true : null,
    excludeBoilerplate: flag('no-boilerplate-filter') ? false : null,
    noiseFilters: flag('no-noise-filter') ? false : null,
    excludeGenerated: flag('include-generated') ? false : null,
    // `--low-priority normal` and `--include-tests` both mean "test/example code takes part".
    excludeLowPriority:
        (flag('include-tests') || str('low-priority') == 'normal')
            ? false
            : null,
  );
  return o;
}

/// What [runRepeatedCode] produced.
class RepeatedCodeRun {
  RepeatedCodeRun(
    this.findings,
    this.files,
    this.errors, {
    this.cancelled = false,
    NoiseStats? noise,
  }) : noise = noise ?? NoiseStats();
  final List<Finding> findings;

  /// What the noise filters removed (`--why-filtered`).
  final NoiseStats noise;
  final int files;
  final List<String> errors;
  final bool cancelled;
}

/// Runs the repeated-code analysis (shared by `dupes` and `scan --repeated`).
Future<RepeatedCodeRun> runRepeatedCode({
  required String target,
  required RunContext c,
  required CloneOptions options,
  String? lowPriorityMode,
  bool complexityWeight = true,
  bool writeState = true,
  bool showNested = false,
  bool libraryHints = true,
  bool includeTests = false,
  void Function(String phase, int done, int total, String? file)? onProgress,
}) async {
  final errs = <String>[];
  final lowMode = lowPriorityMode ?? c.config.lowPriorityMode;
  // `--low-priority normal` / `--include-tests`: the CLI exclude set AND the noise filter's
  // low-priority path filter must both let test/example code through.
  final lowIn = lowMode == 'normal' || includeTests;
  if (lowIn) options = options.copyWith(excludeLowPriority: false);
  final excludes = <String>[
    ...defaultCloneExcludes,
    ...c.config.exclude,
    // Tests/examples are repetitive by nature; don't cluster them unless asked.
    if (!lowIn) ...c.config.lowPriority,
  ];
  final files = walkDartFiles(
    root: target,
    starts: <String>[target],
    excludes: GlobSet(excludes),
    useGitignore: c.useGitignore,
    // Honour the opt-in worktree exclusion from config.
    excludeWorktrees: c.config.excludeWorktrees,
    errors: errs,
  );
  final runner = CloneRunner(jobs: c.jobs);
  final state = writeState && ensureStateDir(target) != null
      ? p.join(target, stateDirName)
      : null;
  final (clusters, units) = await runner.detectClusters(
    root: target,
    files: files,
    options: options,
    graphPath: state == null ? null : p.join(state, 'clone_graph.json'),
    registryPath: state == null ? null : p.join(state, 'clone_ids.json'),
    complexityWeight: complexityWeight,
    onProgress: onProgress ??
        (phase, done, total, file) =>
            c.progress.advance(phase, done, total, file: file),
    isCancelled: () => c.cancel?.isCancelled ?? false,
    maxFileBytes: c.maxFileBytes,
  );
  for (final r in runner.stats.skippedLarge) {
    errs.add(
      '$r: skipped: too large (over ${c.maxFileBytes} bytes; see --max-file-bytes)',
    );
  }
  if (c.cancel?.isCancelled ?? false)
    return RepeatedCodeRun(
      const <Finding>[],
      files.length,
      errs,
      cancelled: true,
    );
  final raw = buildFindings(showNested ? runner.lastAll : clusters, units);
  if (libraryHints && raw.isNotEmpty) {
    final load = await loadLibIndex(projectRoot: target, useCache: c.useCache);
    if (load.index != null) applyLibraryHints(raw, load.index!, target);
  }
  final findings = raw
      .map(
        (m) =>
            Finding.fromJson(jsonDecode(jsonEncode(m)) as Map<String, dynamic>),
      )
      .toList();
  return RepeatedCodeRun(
    findings,
    files.length,
    errs,
    noise: runner.stats.noise,
  );
}

class CoreDupesCommand implements SubcommandRunner {
  @override
  String get name => 'dupes';

  @override
  String get description =>
      'Find repeated code worth extracting into shared helpers (useful with or without saropa_dart_utils)';

  @override
  void configure(ArgParser parser) {
    parser
      ..addFlag('help', abbr: 'h', negatable: false)
      ..addOption(
        'preset',
        allowed: CloneOptions.presetNames,
        help:
            'Threshold bundle: strict (few, certain), balanced, loose or exploratory (many, noisy). '
            'Explicit flags override it',
      )
      ..addOption(
        'min-statements',
        help:
            'Smallest repeated block to report, in statements, integer >= 1 (default 6; preset decides when given)',
      )
      ..addOption(
        'min-occurrences',
        help:
            'Require this many occurrences for blocks of every size, integer >= 2 '
            '(default: 2 for substantial blocks, 3 for small ones; see --min-occurrences-large/-small)',
      )
      ..addOption(
        'min-occurrences-large',
        help:
            'Occurrences needed to report a substantial block (>= --large-block-statements statements or '
            '>= --large-block-tokens tokens), integer >= 2 (default 2)',
      )
      ..addOption(
        'min-occurrences-small',
        help:
            'Occurrences needed to report a small block, integer >= 2 (default 3; small repeats are idioms unless they recur)',
      )
      ..addOption(
        'large-block-statements',
        help:
            'A block with at least this many meaningful statements is substantial (default 8)',
      )
      ..addOption(
        'large-block-tokens',
        help:
            'A block with at least this many tokens is substantial (default 60)',
      )
      ..addOption(
        'similarity',
        help:
            'How alike two blocks must be to count as repeats, 0-1 (token-LCS ratio, size adjusted; default 0.85)',
      )
      ..addOption(
        'min-tokens',
        help:
            'Ignore fuzzy (non-identical) matches shorter than this many tokens',
      )
      ..addOption(
        'max-gap',
        help:
            'Longest run of inserted/deleted tokens a fuzzy match may contain',
      )
      ..addFlag(
        'ignore-literals',
        negatable: false,
        help:
            'Treat blocks that differ only in literal values as identical (on by default except in preset strict)',
      )
      ..addFlag(
        'ignore-identifiers',
        negatable: false,
        help: 'Also ignore member/method names when comparing',
      )
      ..addFlag(
        'ignore-types',
        negatable: false,
        help: 'Also ignore type names when comparing',
      )
      ..addFlag(
        'call-order-insensitive',
        negatable: false,
        help: 'Do not require calls to appear in the same order',
      )
      ..addFlag(
        'cross-file-only',
        negatable: false,
        help: 'Only report repeats that span more than one file',
      )
      ..addFlag(
        'include-tests',
        negatable: false,
        help: 'Include test code in clusters',
      )
      ..addFlag(
        'no-boilerplate-filter',
        negatable: false,
        help: 'Do not drop boilerplate (equals, toString, copyWith, ...)',
      )
      ..addFlag(
        'no-noise-filter',
        negatable: false,
        help:
            'Turn the noise filters off (generated code, data tables, test/example paths, tiny clusters)',
      )
      ..addFlag(
        'include-generated',
        negatable: false,
        help:
            'Cluster generated code too (generated headers, .g/.freezed/.pb files, l10n, FFI bindings)',
      )
      ..addFlag(
        'why-filtered',
        negatable: false,
        help:
            'Say how many files and clusters each noise filter removed (text: stderr; json: meta.noise)',
      )
      ..addOption(
        'sweep',
        valueHelp: 'FROM:TO:STEP',
        help:
            'Print cluster counts per similarity threshold (e.g. 0.6:0.95:0.05) instead of findings; re-uses the saved graph',
      )
      ..addOption(
        'explain-pair',
        valueHelp: 'A,B',
        help:
            'Explain why two locations are (not) similar: path:line,path:line (or path:line plus the second as a positional argument)',
      )
      ..addFlag(
        'show-nested',
        negatable: false,
        help:
            'Also list clusters that are explained by (nested in) a bigger cluster',
      )
      ..addOption(
        'engine',
        defaultsTo: 'classic',
        allowedHelp: <String, String>{
          'classic': 'token-LCS clone detector (the only engine in this build)',
        },
        help:
            'Clone engine [classic]. `ulf` is reserved for the unified-hash engine and not available yet',
      )
      ..addOption(
        'min-confidence',
        help: 'Hide findings below this confidence, 0-1 (default: show all)',
      )
      ..addOption(
        'fail-on',
        allowed: <String>['info', 'warning', 'none'],
        help: 'Severity that makes the exit code 1 (default: config failOn)',
      )
      ..addOption(
        'format',
        abbr: 'f',
        defaultsTo: 'text',
        help: 'Output format',
        allowed: <String>['text', 'json', 'jsonl', 'sarif', 'md', 'html'],
      )
      ..addFlag(
        'no-complexity-weight',
        negatable: false,
        help:
            'Rank clusters by size only (default also weights by code complexity)',
      )
      ..addOption(
        'low-priority',
        allowed: <String>['skip', 'low', 'normal'],
        help:
            'How to treat tests/examples/tooling (default: left out of clusters; normal includes them)',
      )
      ..addOption(
        'catalog-dir',
        hide: true,
        help: 'Accepted for parity with scan; dupes does not use the catalog',
      )
      ..addFlag(
        'no-log',
        negatable: false,
        help:
            'Do not write .saropa/scan/ (leave the scanned directory untouched)',
      );
  }

  @override
  Future<int> run(ArgResults args, RunContext c) async {
    final target = args.rest.isNotEmpty && !_isPairArg(args)
        ? p.normalize(p.absolute(args.rest.first))
        : c.root;
    final cancel = c.cancel;
    final minConf = args['min-confidence'] == null
        ? null
        : double.tryParse(args.option('min-confidence')!);
    if (args['min-confidence'] != null &&
        (minConf == null || minConf < 0 || minConf > 1)) {
      throw const FormatException(
        '--min-confidence must be a number between 0 and 1',
      );
    }
    final engine = args.option('engine')!;
    if (engine != 'classic') {
      c.err.writeln(
        'Error: --engine $engine is not available in this build. Supported engines: classic. '
        '(`ulf`, the unified-hash engine, is reserved and not installed yet.)',
      );
      return 2;
    }
    final options = buildCloneOptions(args, c.config);
    final noLog = args['no-log'] == true;
    final sw = Stopwatch()..start();
    final state = noLog || ensureStateDir(target) == null
        ? null
        : p.join(target, stateDirName);

    final sweepSpec = args.option('sweep');
    if (sweepSpec != null)
      return _sweep(
        sweepSpec,
        target,
        options,
        state,
        c,
        lowIn: args['include-tests'] == true ||
            (args['low-priority'] ?? c.config.lowPriorityMode) == 'normal',
      );
    final pair = args.option('explain-pair');
    if (pair != null) return _explain(pair, args, target, options, c);

    c.progress.start(<String>['discover', 'extract', 'clones']);
    c.progress.beginPhase('discover');
    final RepeatedCodeRun run;
    try {
      run = await runRepeatedCode(
        target: target,
        c: c,
        options: options,
        lowPriorityMode: args.option('low-priority'),
        complexityWeight: args['no-complexity-weight'] != true,
        writeState: !noLog,
        showNested: args['show-nested'] == true,
        includeTests: args['include-tests'] == true,
      );
    } on Object catch (e) {
      c.progress.error('$e');
      rethrow;
    }
    if (run.cancelled) {
      c.progress.done(<String, dynamic>{
        'cancelled': true,
        'signal': cancel!.reason,
        'files': run.files,
      });
      return cancel.reason == 'SIGINT' ? 130 : 143;
    }
    var findings = run.findings;
    if (minConf != null)
      findings = findings.where((f) => f.confidence >= minConf).toList();
    for (final e in run.errors) {
      c.err.writeln('warning: $e');
    }
    final format = args.option('format')!;
    final whyFiltered = args['why-filtered'] == true;
    c.out.write(
      render(
        format,
        findings,
        root: target,
        filesScanned: run.files,
        textFooter: false,
        resolve: resolveSummary(),
        libmatch: libmatchSummary(),
        meta:
            whyFiltered ? <String, dynamic>{'noise': run.noise.toJson()} : null,
      ),
    );
    if (whyFiltered && format != 'json') c.err.writeln(run.noise.describe());
    // With `--progress jsonl` stderr must stay pure JSON lines; the `done` event carries the totals.
    if (format == 'text' && c.progress.mode != ProgressMode.jsonl) {
      c.err.writeln(
        '${renderFooter(findings, filesScanned: run.files, elapsed: sw.elapsed)} [${options.describe()}: '
        '${options.minOccurrencesLarge} occurrences for substantial blocks, ${options.minOccurrencesSmall} for small].',
      );
    }
    final failOn = (args.option('fail-on')) ?? c.config.failOn;
    final code = exitCodeFor(findings, failOn);
    if (!noLog) {
      ProjectLog(c.root).record(
        command: 'dupes',
        findings: findings,
        filesScanned: run.files,
        exitCode: code,
        elapsed: sw.elapsed,
        errors: run.errors,
      );
    }
    c.progress.done(<String, dynamic>{
      'files': run.files,
      'findings': findings.length,
      'hidden': 0,
      'exitCode': code,
    });
    return code;
  }

  bool _isPairArg(ArgResults args) =>
      args['explain-pair'] != null &&
      !(args.option('explain-pair')!).contains(',') &&
      args.rest.length == 1;

  Future<int> _sweep(
    String spec,
    String target,
    CloneOptions options,
    String? state,
    RunContext c, {
    bool lowIn = false,
  }) async {
    final parts = spec.split(':');
    final nums = parts.map(double.tryParse).toList();
    if (parts.length != 3 ||
        nums.any((x) => x == null) ||
        nums[2]! <= 0 ||
        nums[0]! > nums[1]! ||
        nums[0]! < 0 ||
        nums[1]! > 1) {
      throw FormatException(
        '--sweep must look like FROM:TO:STEP with 0 <= FROM <= TO <= 1 and STEP > 0 (e.g. 0.6:0.95:0.05), got "$spec"',
      );
    }
    final errs = <String>[];
    final files = walkDartFiles(
      root: target,
      starts: <String>[target],
      excludes: GlobSet(<String>[
        ...defaultCloneExcludes,
        ...c.config.exclude,
        if (!lowIn) ...c.config.lowPriority,
      ]),
      useGitignore: c.useGitignore,
      // Honour the opt-in worktree exclusion from config.
      excludeWorktrees: c.config.excludeWorktrees,
      errors: errs,
    );
    final rows = await CloneRunner(jobs: c.jobs).sweep(
      root: target,
      from: nums[0]!,
      to: nums[1]!,
      step: nums[2]!,
      options: options,
      graphPath: state == null ? null : p.join(state, 'clone_graph.json'),
      files: files,
      isCancelled: () => c.cancel?.isCancelled ?? false,
    );
    c.out.writeln(formatSweep(rows));
    return 0;
  }

  Future<int> _explain(
    String pair,
    ArgResults args,
    String target,
    CloneOptions options,
    RunContext c,
  ) async {
    final specs = pair
        .split(',')
        .map((x) => x.trim())
        .where((x) => x.isNotEmpty)
        .toList();
    if (specs.length == 1 && args.rest.isNotEmpty) specs.add(args.rest.first);
    if (specs.length != 2) {
      throw const FormatException(
        '--explain-pair needs two locations: --explain-pair a.dart:12,b.dart:40',
      );
    }
    final ex = await CloneRunner(jobs: 1)
        .explainPair(root: target, a: specs[0], b: specs[1], options: options);
    if (ex == null) {
      c.err.writeln(
        'No function or statement block found at ${specs[0]} or ${specs[1]} (paths are relative to $target).',
      );
      return 2;
    }
    c.out.writeln(ex.toText());
    return 0;
  }
}
