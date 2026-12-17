/// Command line front end (`bin/saropa_scan.dart` is a thin wrapper).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:crypto/crypto.dart' show sha1;
import 'package:path/path.dart' as p;

import 'catalog/catalog.dart';
import 'catalog/embed_gen.dart';
import 'catalog/util_version.dart';
import 'libmatch/libmatch.dart' show prebuiltIndexName, writeLibIndexFile;
import 'config.dart';
import 'config_edit.dart';
import 'discovery.dart' show readExcludeFile;
import 'dupes_command.dart';
import 'governor/governor.dart';
import 'models.dart';
import 'pipeline.dart';
import 'progress.dart';
import 'report/report.dart';
import 'runner_api.dart';
import 'runner_wiring.dart';
import 'scan.dart';
import 'signals.dart';
import 'state_dir.dart';
import 'verify/apply_verification.dart';
import 'verify/verify_cli.dart' show runVerifyCatalog;

const String _usageHead =
    '''saropa_scan - finds where your code could use saropa_dart_utils, and finds repeated
code worth extracting into shared helpers (useful with or without the package)

Usage: saropa_scan <command> [options]
''';

const String _usageTail = '''
Exit codes: 0 clean, 1 findings at/above --fail-on, 2 tool error,
75 another scan holds the project lock or machine slot (retry later),
130/143 interrupted (SIGINT/SIGTERM; cache flushed, final progress event emitted).
Run `saropa_scan <command> --help` for options; `saropa_scan --version` prints the version.''';

const Map<String, List<String>> _usageGroups = <String, List<String>>{
  'Core': <String>['scan', 'dupes', 'libmatch', 'catalog', 'init', 'exclude'],
  'Fix & undo': <String>[
    'fix',
    'comments',
    'revert',
    'verify-provenance',
    'verify-equivalence',
  ],
  'Duplicates & helpers': <String>['explain-cluster', 'helpers', 'share'],
  'Diagnostics': <String>['doctor', 'explain', 'why-not', 'stats', 'tests'],
  'Extras': <String>[
    'heatmap',
    'ci',
    'hooks',
    'search',
    'pr-description',
    'watch',
    'upstream',
    'ulf',
  ],
};

const Map<String, String> _builtinDescriptions = <String, String>{
  'scan':
      'Find opportunities to use saropa_dart_utils (catalog rules + library match); --repeated also reports repeated code',
  'catalog':
      'Inspect, refresh (--refresh) or verify (--verify) the util catalog and library index',
  'init': 'Write a starter saropa_scan.yaml',
  'exclude':
      'list | add <glob> | remove <glob>: edit `exclude:` in saropa_scan.yaml',
};

/// Top-level help: every registered command, grouped (core, fix & undo, duplicates, diagnostics, extras).
String buildUsage() {
  final all = <String, String>{
    ..._builtinDescriptions,
    for (final e in _runners().entries) e.key: cleanHelp(e.value.description),
  };
  final shown = <String>{};
  final b = StringBuffer(_usageHead);
  for (final g in _usageGroups.entries) {
    final names = <String>[
      for (final n in g.value)
        if (all.containsKey(n) && !shown.contains(n)) n,
    ];
    if (names.isEmpty) continue;
    b.writeln('\n${g.key}:');
    for (final n in names) {
      b.writeln('  ${n.padRight(19)} ${all[n]}');
      shown.add(n);
    }
  }
  final rest = <String>[
    for (final n in all.keys)
      if (!shown.contains(n)) n,
  ];
  if (rest.isNotEmpty) {
    b.writeln('\nOther:');
    for (final n in rest) {
      b.writeln('  ${n.padRight(19)} ${all[n]}');
    }
  }
  b.writeln();
  b.write(_usageTail);
  return b.toString();
}

/// Removes internal workstream tags such as "(WS-C FixRunner)" from help text.
String cleanHelp(String s) =>
    s.replaceAll(RegExp(r'\s*\(?\bWS-[A-Z]\b[^)\n]*\)?'), '').trim();

/// Flags shared by `scan`, `dupes` and `fix` (contract v2).
void addCommonFlags(ArgParser parser) {
  parser
    ..addOption(
      'progress',
      allowed: <String>['auto', 'jsonl', 'bar', 'none'],
      defaultsTo: 'auto',
      help:
          'jsonl = events on stderr; auto = single-line bar on a TTY, silent otherwise',
    )
    ..addOption(
      'jobs',
      abbr: 'j',
      help:
          'Parallel worker isolates: auto (default, adapts to machine load) or a fixed number',
    )
    ..addOption(
      'max-file-bytes',
      help:
          'Skip source files larger than this many bytes (default ${defaultMaxFileBytes ~/ (1024 * 1024)} MiB; reported as "skipped: too large")',
    )
    ..addFlag(
      'no-cache',
      negatable: false,
      help: 'Ignore and do not write .saropa/scan/cache/',
    )
    ..addFlag(
      'no-gitignore',
      negatable: false,
      help: 'Do not honour .gitignore files',
    )
    ..addMultiOption('exclude', help: 'Extra exclude glob (repeatable)')
    ..addOption('exclude-from', help: 'File with one exclude glob per line');
  GovernorOptions.addFlags(parser);
}

/// Parsed [addCommonFlags] values.
class CommonOptions {
  CommonOptions({
    required this.jobs,
    required this.useCache,
    required this.useGitignore,
    required this.excludes,
    this.maxFileBytes = defaultMaxFileBytes,
    this.governor = const GovernorOptions(),
  });

  factory CommonOptions.from(ArgResults res) {
    final int? jobs = parseJobs(res.option('jobs'));
    final from = res.option('exclude-from');
    final mfb = res.options.contains('max-file-bytes')
        ? res.option('max-file-bytes')
        : null;
    final maxBytes = mfb == null ? defaultMaxFileBytes : int.tryParse(mfb);
    // A limit under 1 KiB would skip nearly every source file.
    if (maxBytes == null || maxBytes < 1024) {
      throw FormatException(
        '--max-file-bytes must be an integer >= 1024, got "$mfb"',
      );
    }
    return CommonOptions(
      maxFileBytes: maxBytes,
      jobs: jobs,
      useCache: res['no-cache'] != true,
      useGitignore: res['no-gitignore'] != true,
      excludes: <String>[
        ...(res.multiOption('exclude')),
        if (from != null) ...readExcludeFile(from),
      ],
      governor: res.options.contains('lock')
          ? GovernorOptions.fromArgs(res)
          : const GovernorOptions(),
    );
  }

  /// Resource governance (lock, machine slots, priority, adaptive jobs).
  final GovernorOptions governor;

  final int? jobs;
  final int maxFileBytes;
  final bool useCache;
  final bool useGitignore;
  final List<String> excludes;
}

/// Result of [_acquireGovernor]: a session to release, or an exit code to return.
class _Gov {
  _Gov(this.session, this.exit);
  final GovernorSession? session;
  final int? exit;
}

/// Takes the project lock / machine slot for a heavy command. Returns an exit
/// code (75) when another scan holds them; the session must be released.
Future<_Gov> _acquireGovernor(
  String command,
  String root,
  CommonOptions common,
  StringSink e,
  ProgressReporter progress,
  List<String> fingerprintParts,
) async {
  final gov = Governor(
    options: common.governor.copyWith(fixedJobs: common.jobs),
  );
  final session = await gov.session(
    root,
    command: command,
    err: e,
    progress: progress,
    fingerprint:
        sha1.convert(utf8.encode(fingerprintParts.join('\u0000'))).toString(),
  );
  final acq = await session.acquire();
  if (acq.attached) {
    // The other scan finished: fall through to a normal scan, the cache is warm.
    final again = await session.acquire();
    if (!again.mayScan && !again.attached) {
      e.writeln('saropa_scan: ${again.message}');
      session.release();
      return _Gov(null, again.exitCode);
    }
  } else if (!acq.mayScan) {
    e.writeln('saropa_scan: ${acq.message}');
    session.release();
    return _Gov(null, acq.exitCode);
  }
  return _Gov(session, null);
}

/// `--lenient-verification`: keep unverifiable `safe` catalog rules `safe`.
void addLenientFlag(ArgParser parser) => parser.addFlag(
      'lenient-verification',
      negatable: false,
      help:
          'Keep `safe` catalog rules that verification could not prove (default: strict, they are downgraded to review)',
    );

int _interruptCode(CancelToken c) =>
    c.reason == 'SIGINT' ? 130 : (c.reason == 'SIGTERM' ? 143 : 2);

/// Runs the CLI and returns the exit code.
///
/// [cancel] lets embedders (and tests) cancel a run; when null, SIGINT/SIGTERM
/// are wired to an internal token.
Future<int> runCli(
  List<String> args, {
  StringSink? out,
  StringSink? err,
  CancelToken? cancel,
}) async {
  final o = out ?? stdout;
  final e = err ?? stderr;
  if (args.isNotEmpty && (args.first == '--version' || args.first == '-V')) {
    o.writeln('saropa_scan $toolVersion');
    return 0;
  }
  if (args.isEmpty) {
    e.writeln(buildUsage()); // an error: usage goes to stderr
    return 2;
  }
  if (args.first == '--help' || args.first == '-h' || args.first == 'help') {
    o.writeln(buildUsage());
    return 0;
  }
  final cmd = args.first;
  final rest = args.sublist(1);
  final token = cancel ?? CancelToken();
  // Only the long-running commands need graceful cancellation, and only when the
  // embedder has not supplied its own token. watchStopSignals skips signals the
  // host cannot watch (SIGTERM on Windows).
  final subs =
      cancel == null && (cmd == 'scan' || cmd == 'fix' || cmd == 'dupes')
          ? watchStopSignals(token.cancel)
          : <StreamSubscription<ProcessSignal>>[];
  try {
    switch (cmd) {
      case 'scan':
        return await _scan(rest, o, e, token);
      case 'catalog':
        return await _catalog(rest, o, e);
      case 'init':
        return _init(rest, o, e);
      case 'exclude':
        return _exclude(rest, o, e);
      default:
        final runner = _runners()[cmd];
        if (runner == null) {
          final near = _nearest(cmd, <String>[
            'scan',
            'fix',
            'dupes',
            'catalog',
            'init',
            'exclude',
            ...optionalRunners().keys,
          ]);
          e.writeln(
            'Unknown command: $cmd${near == null ? '' : ' (did you mean "$near"?)'}\n\n${buildUsage()}',
          );
          return 2;
        }
        return await _dispatch(runner, rest, o, e, token);
    }
  } on FormatException catch (ex) {
    e.writeln('Error: ${ex.message}');
    return 2;
  } on FileSystemException catch (ex) {
    // stdout closed early (`| head`): exit quietly.
    if (isBrokenPipe(ex)) {
      return 0;
    }
    e.writeln('Error: $ex');
    return 2;
  } on Object catch (ex) {
    e.writeln('Error: $ex');
    return 2;
  } finally {
    for (final s in subs) {
      unawaited(s.cancel());
    }
    _announceStateMigration(args, e);
  }
}

/// Prints the one-time state-dir migration notice to [e] (stderr, so stdout
/// and `--format json` stay clean). The notice is always consumed so it can
/// never leak into a later run in the same process, but it is printed only
/// when the run is allowed to be chatty: `--no-log` promises no side-effect
/// noise, and `--progress jsonl` makes stderr pure JSON lines.
void _announceStateMigration(List<String> args, StringSink e) {
  final String? notice = takeMigrationNotice();
  if (notice == null || args.contains('--no-log')) {
    return;
  }
  final int pi = args.indexOf('--progress');
  final bool jsonl =
      args.contains('--progress=jsonl') ||
      (pi >= 0 && pi + 1 < args.length && args[pi + 1] == 'jsonl');
  if (!jsonl) {
    e.writeln(notice);
  }
}

/// Nearest ancestor of [start] holding saropa_scan.yaml or pubspec.yaml.
String findProjectRoot(String start) {
  var dir = p.normalize(p.absolute(start));
  if (FileSystemEntity.isFileSync(dir)) dir = p.dirname(dir);
  final origin = dir;
  while (true) {
    if (File(p.join(dir, configFileName)).existsSync() ||
        File(p.join(dir, 'pubspec.yaml')).existsSync()) {
      return dir;
    }
    final parent = p.dirname(dir);
    if (parent == dir) return origin;
    dir = parent;
  }
}

/// Optional subcommands; `dupes` is the CLI-owned implementation.
Map<String, SubcommandRunner> _runners() => <String, SubcommandRunner>{
      ...optionalRunners(),
      'dupes': CoreDupesCommand(),
    };

/// True for a write error caused by the reader going away (EPIPE / ERROR_BROKEN_PIPE).
bool isBrokenPipe(Object e) {
  if (e is! FileSystemException) return false;
  final code = e.osError?.errorCode;
  if (code == 32 || code == 109 || code == 232) return true;
  return e.message.contains('Broken pipe') ||
      (e.osError?.message.contains('Broken pipe') ?? false);
}

/// Entry point for `bin/saropa_scan.dart`: runs [runCli], flushes stdout and
/// turns a closed stdout (EPIPE) into a quiet exit instead of a crash.
Future<int> runCliMain(List<String> args) async {
  var code = 2;
  final done = Completer<int>();
  runZonedGuarded(
    () async {
      try {
        code = await runCli(args);
        try {
          await stdout.flush();
        } on FileSystemException catch (e) {
          if (!isBrokenPipe(e)) rethrow;
          code = 0;
        }
      } finally {
        if (!done.isCompleted) done.complete(code);
      }
    },
    (Object error, StackTrace st) {
      if (isBrokenPipe(error)) {
        if (!done.isCompleted) done.complete(0);
        return;
      }
      stderr.writeln('Error: $error');
      if (!done.isCompleted) done.complete(2);
    },
  );
  return done.future;
}

String? _nearest(String cmd, List<String> names) {
  String? best;
  var bestD = 3;
  for (final n in names) {
    final d = _distance(cmd, n);
    if (d < bestD) {
      bestD = d;
      best = n;
    }
  }
  return best;
}

int _distance(String a, String b) {
  var prev = List<int>.generate(b.length + 1, (i) => i);
  for (var i = 1; i <= a.length; i++) {
    final cur = <int>[i, ...List<int>.filled(b.length, 0)];
    for (var j = 1; j <= b.length; j++) {
      final cost = a[i - 1] == b[j - 1] ? 0 : 1;
      cur[j] = [
        prev[j] + 1,
        cur[j - 1] + 1,
        prev[j - 1] + cost,
      ].reduce((x, y) => x < y ? x : y);
    }
    prev = cur;
  }
  return prev[b.length];
}

/// Result of [_loadCatalog]: the catalog plus how many `safe` rules the
/// verification report downgraded.
class _CatalogLoad {
  _CatalogLoad(
    this.loaded,
    this.downgraded,
    this.verifiedCount, {
    this.unprovenDowngraded = 0,
  });
  final LoadedCatalog loaded;
  final int downgraded;
  final int verifiedCount;

  /// `safe` rules downgraded to `review` because their safety was not proven.
  final int unprovenDowngraded;
  List<CatalogEntry> get entries => loaded.entries;
}

/// Loads the catalog (`--catalog-dir` > `SAROPA_SCAN_CATALOG` > disk > built-in),
/// applies `verification.json` when present, and layers config `catalog:` dirs.
Future<_CatalogLoad> _loadCatalog(
  ScanConfig cfg,
  String root,
  String? override, {
  bool lenient = false,
}) async {
  var down = 0;
  var ok = 0;
  var unproven = 0;
  // Strict by default: the CLI flag only ever relaxes, the config key may too.
  final strict = !lenient && cfg.strictVerification;
  final loaded = await resolveCatalog(
    override: override,
    overlayDirs: <Directory>[
      for (final d in cfg.catalogDirs)
        Directory(p.isAbsolute(d) ? d : p.join(root, d)),
    ],
    applyReport: (entries, report) {
      final r = applyVerificationDetailed(entries, report, strict: strict);
      down = r.downgraded.length;
      ok = r.verified.length;
      unproven = r.safeUnprovenDowngraded;
      return r.entries;
    },
  );
  return _CatalogLoad(loaded, down, ok, unprovenDowngraded: unproven);
}

String _emptyCatalogMessage(LoadedCatalog c) =>
    'Error: no matchable rules found in the catalog (source: ${c.origin}). A scan with no rules would report "clean" '
    'for everything, so it was refused.\n'
    'Set SAROPA_SCAN_CATALOG or --catalog-dir to a directory of catalog *.json files, or rebuild with the embedded '
    'catalog (dart run tool/gen_embed.dart).';

Future<int> _dispatch(
  SubcommandRunner r,
  List<String> rest,
  StringSink o,
  StringSink e,
  CancelToken cancel,
) async {
  final parser = ArgParser();
  r.configure(parser);
  if (!parser.options.containsKey('progress')) addCommonFlags(parser);
  // Runners that did not declare the flag themselves still accept it.
  if (!parser.options.containsKey('lenient-verification')) {
    addLenientFlag(parser);
  }
  final res = parser.parse(rest);
  if (res['help'] == true) {
    o.writeln(
      'saropa_scan ${r.name} - ${cleanHelp(r.description)}\n${parser.usage}',
    );
    return 0;
  }
  final start = res.rest.isNotEmpty ? res.rest.first : Directory.current.path;
  final root = findProjectRoot(start);
  final common = CommonOptions.from(res);
  final cfg0 = ScanConfig.load(root);
  final cfg = cfg0.copyWith(
    exclude: <String>[...cfg0.exclude, ...common.excludes],
  );
  final load = await _loadCatalog(
    cfg,
    root,
    parser.options.containsKey('catalog-dir')
        ? res.option('catalog-dir')
        : null,
    lenient: res['lenient-verification'] == true,
  );
  for (final w in load.loaded.warnings) {
    e.writeln('warning: $w');
  }
  if (load.loaded.isEmpty && r.name != 'dupes') {
    e.writeln(_emptyCatalogMessage(load.loaded));
    return 2;
  }
  final catalog = load.entries;
  final progress0 = progressFor(res.option('progress'), e);
  _Gov? gov;
  if (r.name == 'dupes') {
    gov = await _acquireGovernor('dupes', root, common, e, progress0, <String>[
      ...rest.where(
        (a) => !a.startsWith('--format') && !a.startsWith('--progress'),
      ),
    ]);
    if (gov.exit != null) return gov.exit!;
  }
  try {
    return await _runRunner(
      r,
      res,
      root,
      cfg,
      catalog,
      o,
      e,
      cancel,
      common,
      progress0,
      parser,
    );
  } finally {
    gov?.session?.release();
  }
}

Future<int> _runRunner(
  SubcommandRunner r,
  ArgResults res,
  String root,
  ScanConfig cfg,
  List<CatalogEntry> catalog,
  StringSink o,
  StringSink e,
  CancelToken cancel,
  CommonOptions common,
  ProgressReporter progress0,
  ArgParser parser,
) {
  return r.run(
    res,
    RunContext(
      root: root,
      config: cfg,
      catalog: catalog,
      out: o,
      err: e,
      progress: progress0,
      cancel: cancel,
      jobs: common.jobs,
      useCache: common.useCache,
      useGitignore: common.useGitignore,
      maxFileBytes: common.maxFileBytes,
      cliExcludes: common.excludes,
    ),
  );
}

Future<int> _scan(
  List<String> rest,
  StringSink o,
  StringSink e,
  CancelToken cancel,
) async {
  final parser = ArgParser()
    ..addFlag('help', abbr: 'h', negatable: false)
    ..addOption(
      'format',
      abbr: 'f',
      defaultsTo: 'text',
      allowed: <String>['text', 'json', 'jsonl', 'sarif', 'md', 'html'],
    )
    ..addOption(
      'output',
      abbr: 'o',
      help: 'Write the report to a file instead of stdout',
    )
    ..addOption(
      'min-confidence',
      help:
          'Only report findings at or above this confidence, 0-1 (overrides the default 0.5 display threshold)',
    )
    ..addFlag(
      'all',
      negatable: false,
      help:
          'Also show low-confidence findings (below 0.5), which are hidden by default',
    )
    ..addFlag(
      'resolve',
      negatable: false,
      help:
          'Verify receiver types of every typed rule with the Dart analyzer (needs `dart pub get` in the target)',
    )
    ..addFlag(
      'no-resolve',
      negatable: false,
      help:
          'Skip the default receiver-type check of ambiguous rules (list./iterable./map./string.); '
          'it runs lazily on files with candidates and, when types cannot be resolved, lowers confidence and keeps fixes at review',
    )
    ..addMultiOption(
      'files',
      splitCommas: false,
      valueHelp: 'path',
      help:
          'Scan only these files (repeatable); e.g. the staged files in a pre-commit hook',
    )
    ..addOption(
      'files-from',
      valueHelp: 'file',
      help:
          'Scan only the files listed in this file, one per line ("-" = stdin)',
    )
    ..addOption(
      'changed-since',
      help: 'Only scan files changed since this git ref',
    )
    ..addOption(
      'baseline',
      help: 'Ignore findings recorded in this baseline file',
    )
    ..addOption(
      'write-baseline',
      help: 'Write current findings to this baseline file',
    )
    ..addOption(
      'fail-on',
      allowed: <String>['info', 'warning', 'none'],
      help: 'Severity that makes exit code 1 (default: config failOn)',
    )
    ..addOption('config', help: 'Path to saropa_scan.yaml')
    ..addOption(
      'low-priority',
      allowed: <String>['skip', 'low', 'normal'],
      help: 'How to treat tests/examples/tooling (default from config: low)',
    )
    ..addOption(
      'catalog-dir',
      help: 'Use this catalog directory instead of the built-in rules',
    )
    ..addFlag(
      'no-lib-match',
      negatable: false,
      help:
          'Skip the library-match stage (on by default: finds code that copies a saropa_dart_utils member; '
          'config `libMatch: false` does the same)',
    )
    ..addFlag(
      'lib-match',
      negatable: false,
      hide: true,
      help: 'Accepted for compatibility: library match is on by default',
    )
    ..addFlag(
      'repeated',
      aliases: <String>['dupes'],
      negatable: false,
      help:
          'Also report repeated code worth extracting into shared helpers (config `scan.repeatedCode: true`); '
          'tune with the `dupes` command options or the `dupes:` config section',
    )
    ..addFlag(
      'exclude-worktrees',
      negatable: false,
      help:
          'Skip nested git worktrees (config `excludeWorktrees: true`; default off)',
    )
    ..addFlag(
      'no-log',
      negatable: false,
      help: 'Do not write .saropa/scan/ project log',
    );
  addCommonFlags(parser);
  addLenientFlag(parser);
  final res = parser.parse(rest);
  if (res['help'] == true) {
    o.writeln(
      'Usage: saropa_scan scan [path] [options]\n'
      'Finds where your code could use saropa_dart_utils: catalog rules plus a library match that spots copies of\n'
      'util implementations. With --repeated it also finds repeated code worth extracting into shared helpers.\n'
      '${parser.usage}',
    );
    return 0;
  }
  final wall = Stopwatch()..start();
  final target = res.rest.isNotEmpty ? res.rest.first : Directory.current.path;
  if (!FileSystemEntity.isDirectorySync(target) &&
      !FileSystemEntity.isFileSync(target)) {
    e.writeln(
      'Error: path not found: $target (current directory: ${Directory.current.path}). '
      'Pass a directory containing pubspec.yaml, or a .dart file.',
    );
    return 2;
  }
  final root = findProjectRoot(target);
  final common = CommonOptions.from(res);
  final govProgress = progressFor(res.option('progress'), e);
  final gov = await _acquireGovernor(
    'scan',
    root,
    common,
    e,
    govProgress,
    <String>[
      ...rest.where(
        (a) =>
            !a.startsWith('--format') &&
            !a.startsWith('--progress') &&
            !a.startsWith('-j') &&
            !a.startsWith('--jobs'),
      ),
    ],
  );
  if (gov.exit != null) return gov.exit!;
  try {
    return await _scanBody(
      res,
      root,
      target,
      common,
      wall,
      o,
      e,
      cancel,
      gov.session,
    );
  } finally {
    gov.session?.release();
  }
}

Future<int> _scanBody(
  ArgResults res,
  String root,
  String target,
  CommonOptions common,
  Stopwatch wall,
  StringSink o,
  StringSink e,
  CancelToken cancel,
  GovernorSession? governor,
) async {
  final cfg0 = ScanConfig.load(root, path: res.option('config'));
  final cfg = cfg0.copyWith(
    lowPriorityMode: res.option('low-priority'),
    exclude: <String>[...cfg0.exclude, ...common.excludes],
    // CLI flag can only turn the option on; absent flag keeps the config value.
    excludeWorktrees: res['exclude-worktrees'] == true ? true : null,
  );
  final load = await _loadCatalog(
    cfg,
    root,
    res.option('catalog-dir'),
    lenient: res['lenient-verification'] == true,
  );
  for (final w in load.loaded.warnings) {
    e.writeln('warning: $w');
  }
  if (load.loaded.isEmpty) {
    e.writeln(_emptyCatalogMessage(load.loaded));
    return 2;
  }
  final catalog = load.entries;
  final absTarget = p.normalize(p.absolute(target));
  final scanPaths =
      absTarget == p.normalize(root) ? <String>[] : <String>[absTarget];

  final minConfStr = res.option('min-confidence');
  final minConf = minConfStr == null ? null : double.tryParse(minConfStr);
  if (minConfStr != null && (minConf == null || minConf < 0 || minConf > 1)) {
    throw FormatException(
      '--min-confidence must be a number between 0 and 1, got "$minConfStr"',
    );
  }
  List<String>? files;
  final filesFrom = res.option('files-from');
  final filesOpt = res.multiOption('files');
  if (filesOpt.isNotEmpty || filesFrom != null) {
    files = <String>[
      ...filesOpt,
      if (filesFrom != null) ...readFileList(filesFrom),
    ];
  }
  final format = res.option('format')!;
  final progress = progressFor(res.option('progress'), e);
  final libMatch = res['no-lib-match'] != true && cfg.libMatch;
  final repeated = res['repeated'] == true || cfg.repeatedCode;
  progress.start(<String>['discover', 'scan']);
  final PipelineResult pr;
  try {
    pr = await runPipeline(
      ScanOptions(
        root: root,
        paths: scanPaths,
        config: cfg,
        minConfidence: minConf,
        changedSince: res.option('changed-since'),
        baselinePath: res.option('baseline'),
        jobs: common.jobs,
        useCache: common.useCache &&
            res['no-log'] != true, // --no-log = leave no .saropa/scan/ files
        useGitignore: common.useGitignore,
        progress: progress,
        cancel: cancel,
        governor: governor,
        maxFileBytes: common.maxFileBytes,
      ),
      catalog,
      files: files,
      resolve: res['resolve'] == true,
      showAll: res['all'] == true,
      libMatch: libMatch,
      autoResolve: res['no-resolve'] != true,
    );
  } on Object catch (ex) {
    progress.error('$ex');
    rethrow;
  }
  final result = pr.scan;
  if (result.cancelled) {
    progress.done(<String, dynamic>{
      'cancelled': true,
      'signal': result.cancelReason,
      'files': result.filesScanned,
      'cached': result.cachedFiles,
    });
    return _interruptCode(cancel);
  }

  for (final w in pr.warnings) {
    e.writeln('warning: $w');
  }
  for (final err in result.errors) {
    e.writeln('warning: $err');
  }
  // Repeated code (opt-in): a peer section of the same report.
  var findings = pr.findings;
  var repeatedCount = 0;
  if (repeated) {
    final rc = RunContext(
      root: root,
      config: cfg,
      catalog: catalog,
      out: o,
      err: e,
      progress: progress,
      cancel: cancel,
      jobs: common.jobs,
      useCache: common.useCache,
      useGitignore: common.useGitignore,
      maxFileBytes: common.maxFileBytes,
    );
    final rr = await runRepeatedCode(
      target: absTarget,
      c: rc,
      options: buildCloneOptions(null, cfg),
      lowPriorityMode: cfg.lowPriorityMode,
      writeState: res['no-log'] != true,
      onProgress: (phase, done, total, file) =>
          progress.advance(phase, done, total, file: file),
    );
    if (rr.cancelled) return _interruptCode(cancel);
    final mc = minConf;
    final extra = mc == null
        ? rr.findings
        : rr.findings.where((f) => f.confidence >= mc).toList();
    repeatedCount = extra.length;
    findings = <Finding>[...findings, ...extra];
  }
  final meta = <String, dynamic>{
    'saropaDartUtils': <String, dynamic>{
      'project': pr.projectUtil.toJson(),
      'libMatch': pr.libMatch?.toJson() ??
          <String, dynamic>{'ran': false, 'disabled': true},
    },
    'strictVerification':
        !(res['lenient-verification'] == true) && cfg.strictVerification,
    'safeRulesDowngradedUnverified': load.unprovenDowngraded,
    'hiddenTypeAmbiguous': pr.hiddenTypeAmbiguous,
  };
  final rs0 = pr.resolveStats;
  final text = render(
    format,
    findings,
    root: root,
    filesScanned: result.filesScanned,
    textFooter: false,
    sections: repeated,
    meta: meta,
    resolve: resolveSummary(
      confirmed: rs0?.confirmed ?? 0,
      dropped: rs0?.dropped ?? 0,
      unresolved: rs0?.unresolved ?? 0,
      hiddenTypeAmbiguous: pr.hiddenTypeAmbiguous,
    ),
    libmatch: pr.libMatch?.toSummaryJson() ?? libmatchSummary(),
  );
  final outFile = res.option('output');
  if (outFile != null) {
    final stateRoot = p.join(p.normalize(p.absolute(root)), stateDirName);
    final absOut = p.normalize(p.absolute(outFile));
    if (p.isWithin(stateRoot, absOut)) {
      // Report outputs inside .saropa/scan go through the state gateway (no symlinks).
      if (!writeStateText(root, p.relative(absOut, from: stateRoot), text)) {
        e.writeln(
          'Error: refusing to write $outFile (symlinked .saropa/scan or file).',
        );
        return 2;
      }
    } else if (FileSystemEntity.isLinkSync(absOut)) {
      e.writeln('Error: refusing to write through symlink $outFile.');
      return 2;
    } else {
      File(outFile)
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(text);
    }
  } else {
    o.write(text);
  }
  final wb = res.option('write-baseline');
  if (wb != null) writeBaseline(wb, pr.all, root: root);

  final failOn = (res.option('fail-on')) ?? cfg.failOn;
  final code = _exitCode(result, findings, failOn);
  // Footer on stderr so stdout stays a clean list of findings. Skipped under
  // `--progress jsonl`: stderr is then pure JSON lines and `done` has the totals.
  if (format == 'text' && progress.mode != ProgressMode.jsonl) {
    e.writeln(
      '${renderFooter(findings, filesScanned: result.filesScanned, hidden: pr.hidden.length, elapsed: wall.elapsed, catalogVersion: load.loaded.version, utilsHeadline: true)}.',
    );
    final rs = pr.resolveStats;
    if (rs != null) {
      final line = renderResolveLine(
        resolveSummary(
          confirmed: rs.confirmed,
          dropped: rs.dropped,
          unresolved: rs.unresolved,
        ),
      );
      if (line != null) e.writeln(line);
    }
    final lm = pr.libMatch;
    e.writeln(
      lm != null
          ? '${lm.footer}.'
          : 'library match: off (${res['no-lib-match'] == true ? '--no-lib-match' : 'libMatch: false'}).',
    );
    final pu = pr.projectUtil;
    e.writeln(
      pu.version == null
          ? 'saropa_dart_utils: not a dependency of this project (suggestions assume you adopt it).'
          : 'saropa_dart_utils ${pu.version} (${pu.source})${lm?.indexUtilVersion == null ? '' : '; library index built for ${lm!.indexUtilVersion}'}.',
    );
    if (load.unprovenDowngraded > 0) {
      e.writeln(
        '${load.unprovenDowngraded} safe rules downgraded (unverified); use --lenient-verification to keep them safe.',
      );
    }
    if (pr.hiddenTypeAmbiguous > 0) {
      e.writeln(
        '${pr.hiddenTypeAmbiguous} type-ambiguous findings hidden: run with a resolvable project / --all',
      );
    }
    for (final l in governor?.footerLines() ?? const <String>[]) {
      e.writeln('note: $l');
    }
    if (findings.any((f) => f.fix != null && f.fix!.edits.isNotEmpty)) {
      e.writeln(
        'Preview fixes: saropa_scan fix --dry-run${scanPaths.isEmpty ? '' : ' ${scanPaths.first}'}',
      );
    }
  }
  progress.done(<String, dynamic>{
    'files': result.filesScanned,
    'findings': findings.length,
    'utilsOpportunities': findings.where(isUtilsOpportunity).length,
    'repeatedCode': repeatedCount,
    'hidden': pr.hidden.length,
    'cached': result.cachedFiles,
    'prefiltered': result.prefilteredFiles,
    'errors': result.errors.length,
    'exitCode': code,
    if (governor != null) 'governor': governor.summary(),
  });
  if (res['no-log'] != true) {
    ProjectLog(root).record(
      command: 'scan',
      findings: findings,
      filesScanned: result.filesScanned,
      exitCode: code,
      elapsed: result.elapsed,
      errors: result.errors,
    );
  }
  return code;
}

int _exitCode(ScanResult r, List<Finding> shown, String failOn) {
  if (r.errors.any((m) => m.startsWith('Path not found'))) return 2;
  return exitCodeFor(shown, failOn);
}

/// Regenerates lib/src/catalog/builtin_catalog.g.dart when [dir] belongs to a
/// source checkout (`<pkg>/assets/catalog` next to `<pkg>/lib/src/catalog`).
String? _regenEmbedded(Directory dir) {
  final pkg = p.dirname(p.dirname(p.normalize(p.absolute(dir.path))));
  final target = Directory(p.join(pkg, 'lib', 'src', 'catalog'));
  if (!target.existsSync()) return null;
  final out = File(p.join(target.path, 'builtin_catalog.g.dart'));
  writeBuiltinCatalog(dir, out);
  return out.path;
}

Future<int> _catalog(List<String> rest, StringSink o, StringSink e) async {
  final parser = ArgParser()
    ..addFlag('help', abbr: 'h', negatable: false)
    ..addFlag(
      'refresh',
      negatable: false,
      help:
          'Regenerate generated.json (and the embedded catalog) from the library sources',
    )
    ..addOption('lib', help: 'Library lib/ directory to derive entries from')
    ..addOption(
      'catalog-dir',
      help:
          'Catalog directory (default: the package assets/catalog, else the built-in rules)',
    )
    ..addFlag(
      'embed',
      negatable: false,
      help:
          'Regenerate lib/src/catalog/builtin_catalog.g.dart from the catalog directory',
    )
    ..addFlag('list', negatable: false, help: 'List matchable rules')
    ..addFlag(
      'verify',
      negatable: false,
      help:
          'Check every safe rule against its replacement by running samples; writes verification.json. Requires --allow-exec',
    )
    ..addFlag(
      'allow-exec',
      negatable: false,
      help:
          'Permit --verify to run generated Dart code (executes code, no OS sandbox: network and files are not isolated)',
    )
    ..addOption(
      'repo-root',
      help:
          '--verify: the saropa_dart_utils checkout (default: found above the catalog dir)',
    )
    ..addOption(
      'batch-size',
      defaultsTo: '40',
      help: '--verify: rules per harness process',
    )
    ..addFlag(
      'trust-repo-package-config',
      negatable: false,
      help:
          '--verify: resolve packages from the repo .dart_tool/package_config.json',
    )
    ..addOption(
      'dart',
      help: '--verify: dart executable to run harnesses with',
    );
  addLenientFlag(parser);
  final res = parser.parse(rest);
  if (res['help'] == true) {
    o.writeln(
      'Usage: saropa_scan catalog [--list] [--refresh] [--embed] [--verify --allow-exec]\n${parser.usage}',
    );
    return 0;
  }
  final explicit = res.option('catalog-dir');
  final dir =
      explicit != null ? Directory(explicit) : await defaultCatalogDir();
  if (res['verify'] == true) {
    if (res['allow-exec'] != true) {
      e.writeln(
        'Error: catalog --verify runs generated Dart code (the util library under test plus harness code) with '
        'no OS sandbox.\nRe-run with --allow-exec to confirm.',
      );
      return 2;
    }
    if (!dir.existsSync()) {
      e.writeln(
        'Error: catalog directory not found: ${dir.path}. --verify writes verification.json next to the rules; '
        'pass --catalog-dir <package>/assets/catalog.',
      );
      return 2;
    }
    e.writeln(
      'warning: --allow-exec: harness code will be executed (scrubbed env, killed on timeout, no OS sandbox).',
    );
    final sink = IOSink(_StringConsumer(o));
    final code = await runVerifyCatalog(<String>[
      '--catalog-dir',
      dir.path,
      '--allow-exec',
      '--batch-size',
      res.option('batch-size')!,
      if (res['repo-root'] != null) ...<String>[
        '--repo-root',
        res.option('repo-root')!,
      ],
      if (res['dart'] != null) ...<String>['--dart', res.option('dart')!],
      if (res['trust-repo-package-config'] == true)
        '--trust-repo-package-config',
    ], out: sink);
    await sink.flush();
    final regen = _regenEmbedded(dir);
    if (regen != null) o.writeln('Updated $regen');
    return code;
  }
  if (res['embed'] == true) {
    final regen = _regenEmbedded(dir);
    if (regen == null) {
      e.writeln(
        'Error: ${dir.path} is not inside a source checkout (no lib/src/catalog next to assets/).',
      );
      return 2;
    }
    o.writeln('Wrote $regen');
    return 0;
  }
  if (res['refresh'] == true) {
    var libPath = res.option('lib');
    if (libPath == null) {
      var d = p.normalize(p.absolute(dir.path));
      for (var i = 0; i < 6 && libPath == null; i++) {
        d = p.dirname(d);
        final pub = File(p.join(d, 'pubspec.yaml'));
        if (pub.existsSync() &&
            pub.readAsStringSync().contains(
                  RegExp(r'^name:\s*saropa_dart_utils', multiLine: true),
                )) {
          libPath = p.join(d, 'lib');
        }
      }
    }
    if (libPath == null || !Directory(libPath).existsSync()) {
      e.writeln('Cannot find the library lib/ directory; pass --lib.');
      return 2;
    }
    final entries = generateCatalog(Directory(libPath));
    final pkgRoot = utilPackageRootOfLib(libPath);
    writeGenerated(
      dir,
      entries,
      utilVersion: pkgRoot == null ? null : readPubspecVersion(pkgRoot),
    );
    o.writeln(
      'Wrote ${entries.length} entries to ${p.join(dir.path, 'generated.json')}',
    );
    writeCatalogMeta(dir, pkgRoot);
    o.writeln(
      'Wrote ${p.join(dir.path, catalogMetaName)} (utilVersion ${pkgRoot == null ? 'unknown' : readPubspecVersion(pkgRoot)})',
    );
    // Library index (libmatch corpus): every public util member with its template and `since`.
    final idx = writeLibIndexFile(libPath, p.join(dir.path, prebuiltIndexName));
    o.writeln(
      'Wrote ${p.join(dir.path, prebuiltIndexName)}: ${idx.members.length} members '
      '(${idx.members.where((m) => m.matchable).length} matchable), util ${idx.utilVersion ?? 'unknown'}',
    );
    final regen = _regenEmbedded(dir);
    if (regen != null) o.writeln('Updated $regen');
    return 0;
  }
  var down = 0;
  var ok = 0;
  var unproven = 0;
  final strictCat = res['lenient-verification'] != true &&
      ScanConfig.load(findProjectRoot(Directory.current.path))
          .strictVerification;
  final loaded = await resolveCatalog(
    override: explicit,
    applyReport: (entries, report) {
      final r = applyVerificationDetailed(entries, report, strict: strictCat);
      down = r.downgraded.length;
      ok = r.verified.length;
      unproven = r.safeUnprovenDowngraded;
      return r.entries;
    },
  );
  final all = loaded.entries;
  final matchable = all.where((x) => x.isMatchable).toList();
  o.writeln(
    '${all.length} entries (${matchable.length} matchable rules) from ${loaded.origin}; catalog ${loaded.version}',
  );
  if (loaded.verification != null) {
    o.writeln(
      'verification: $ok safe rules verified, $down downgraded to review',
    );
    if (unproven > 0) o.writeln('$unproven safe rules downgraded (unverified)');
  }
  final catUtil = await catalogUtilVersion(catalogDir: explicit);
  o.writeln(
    'catalog built for saropa_dart_utils ${catUtil ?? 'unknown version'}',
  );
  if (res['list'] == true) {
    for (final x in matchable) {
      o.writeln('  ${x.id}  [${x.matcher}, ${x.safety}, ${x.confidence}]');
    }
  }
  return matchable.isEmpty ? 2 : 0;
}

/// Adapts a [StringSink] to the [StreamConsumer] an [IOSink] needs.
class _StringConsumer implements StreamConsumer<List<int>> {
  _StringConsumer(this.sink);
  final StringSink sink;

  @override
  Future<void> addStream(Stream<List<int>> stream) =>
      stream.transform(utf8.decoder).forEach(sink.write);

  @override
  Future<void> close() async {}
}

int _init(List<String> rest, StringSink o, StringSink e) {
  final parser = ArgParser()
    ..addFlag('help', abbr: 'h', negatable: false)
    ..addFlag('force', negatable: false);
  final res = parser.parse(rest);
  if (res['help'] == true) {
    o.writeln('Usage: saropa_scan init [dir] [--force]\n${parser.usage}');
    return 0;
  }
  final dir = res.rest.isNotEmpty ? res.rest.first : Directory.current.path;
  final f = File(p.join(dir, configFileName));
  if (f.existsSync() && res['force'] != true) {
    e.writeln('${f.path} already exists (use --force to overwrite).');
    return 2;
  }
  f.writeAsStringSync(initTemplate);
  o.writeln('Wrote ${f.path}');
  o.writeln('Tip: add ".saropa/scan/" to your .gitignore.');
  return 0;
}

int _exclude(List<String> rest, StringSink o, StringSink e) {
  final parser = ArgParser()
    ..addFlag('help', abbr: 'h', negatable: false)
    ..addOption(
      'root',
      help:
          'Project root (default: nearest saropa_scan.yaml / pubspec.yaml from cwd)',
    )
    ..addOption('config', help: 'Path to saropa_scan.yaml')
    ..addFlag('json', negatable: false, help: 'list: print a JSON array')
    ..addFlag(
      'all',
      negatable: false,
      help: 'list: include built-in default excludes',
    );
  final res = parser.parse(rest);
  if (res['help'] == true || res.rest.isEmpty) {
    o.writeln(
      'Usage: saropa_scan exclude list|add <glob>|remove <glob> [options]\n${parser.usage}',
    );
    return res['help'] == true ? 0 : 2;
  }
  final root = res['root'] != null
      ? p.normalize(p.absolute(res.option('root')!))
      : findProjectRoot(Directory.current.path);
  final file = configFileFor(root, path: res.option('config'));
  final sub = res.rest.first;
  final glob = res.rest.length > 1 ? res.rest[1] : null;
  switch (sub) {
    case 'list':
      final user = readExcludes(file);
      final all = <String>[if (res['all'] == true) ...defaultExcludes, ...user];
      if (res['json'] == true) {
        o.writeln(jsonEncode(all));
      } else if (all.isEmpty) {
        o.writeln('(no excludes in ${file.path})');
      } else {
        all.forEach(o.writeln);
      }
      return 0;
    case 'add':
      if (glob == null) {
        e.writeln('exclude add needs a glob.');
        return 2;
      }
      final added = addExclude(file, glob);
      o.writeln(
        added
            ? 'Added "$glob" to ${file.path}'
            : '"$glob" is already excluded.',
      );
      return 0;
    case 'remove':
      if (glob == null) {
        e.writeln('exclude remove needs a glob.');
        return 2;
      }
      final removed = removeExclude(file, glob);
      o.writeln(
        removed
            ? 'Removed "$glob" from ${file.path}'
            : '"$glob" was not in ${file.path}.',
      );
      return removed ? 0 : 1;
    default:
      e.writeln('Unknown exclude action: $sub (use list, add, remove).');
      return 2;
  }
}
