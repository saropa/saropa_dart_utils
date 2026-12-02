/// `saropa_scan libmatch`: finds project code that (nearly) copies a
/// saropa_dart_utils implementation and derives the exact replacing call.
library;

import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:path/path.dart' as p;

import '../catalog/catalog.dart' show defaultCatalogDir;
import '../libmatch/libmatch.dart';
import '../models.dart';
import '../report/report.dart'
    show libmatchSummary, render, resolveSummary, toJsonDocument;
import '../runner_api.dart';
import '../scan.dart';

const JsonEncoder _pretty = JsonEncoder.withIndent('  ');

/// `saropa_scan libmatch [path] [--min-similarity N] [--preset strict|balanced|loose]
/// [--format text|json|jsonl|sarif|md|html] [--include-unproven] [--derive-catalog out.json]`.
class LibMatchCommand implements SubcommandRunner {
  @override
  String get name => 'libmatch';

  @override
  String get description =>
      'Find code that copies a saropa_dart_utils implementation and propose the exact util call';

  @override
  void configure(ArgParser parser) {
    parser
      ..addFlag('help', abbr: 'h', negatable: false)
      ..addOption(
        'min-similarity',
        help: 'Near-copy similarity floor, 0..1 (default from --preset)',
      )
      ..addOption(
        'preset',
        allowed: <String>['strict', 'balanced', 'loose'],
        defaultsTo: 'balanced',
        help: 'Threshold bundle',
      )
      ..addOption(
        'format',
        allowed: <String>['text', 'json', 'jsonl', 'sarif', 'md', 'html'],
        defaultsTo: 'text',
        help: 'Output format',
      )
      ..addFlag(
        'include-unproven',
        negatable: false,
        help:
            'Also report exact matches whose round-trip proof was inconclusive (review tier)',
      )
      ..addFlag(
        'diverges',
        defaultsTo: true,
        help: 'Report near copies that differ from the util (latent-bug leads)',
      )
      ..addFlag(
        'literals',
        defaultsTo: true,
        help: 'Report copies that differ only in literals (review tier)',
      )
      ..addOption(
        'derive-catalog',
        help:
            'Write candidate catalog rules derived from proven matches to this file',
      )
      ..addOption(
        'flutter',
        allowed: <String>['auto', 'yes', 'no'],
        defaultsTo: 'auto',
        help:
            'Suggest Flutter-dependent utils (auto = only when the project depends on Flutter)',
      )
      ..addOption(
        'candidates',
        allowed: <String>['kgram', 'ulf', 'both'],
        defaultsTo: 'both',
        help:
            'Candidate provider: kgram (anchor k-gram voting), ulf (structural hash), both (union)',
      )
      ..addOption(
        'ulf-levels',
        defaultsTo: '2',
        help:
            'Highest ULF level used for candidates (1 alpha, 2 +literals, 3 shape)',
      )
      ..addOption(
        'lib',
        help:
            'saropa_dart_utils lib/ directory to index (default: prebuilt index or installed package)',
      )
      ..addOption('index', help: 'Prebuilt util index file (libindex.json)')
      ..addFlag(
        'build-index',
        negatable: false,
        help: 'Write the prebuilt util index (see --out) and exit',
      )
      ..addOption(
        'out',
        help:
            'With --build-index: output file (default: <catalog dir>/libindex.json)',
      )
      ..addFlag(
        'catalog-dedupe',
        defaultsTo: true,
        help:
            'Prefer hand-written catalog findings; mark agreeing libmatch findings as corroborated',
      )
      ..addFlag(
        'explain',
        negatable: false,
        help:
            'Also list candidates that were found but rejected, with the reason',
      )
      ..addFlag(
        'cache',
        defaultsTo: true,
        help: 'Use .saropa_scan/ content-hash caches',
      )
      ..addOption(
        'root',
        help: 'Project root (default: nearest saropa_scan.yaml / pubspec.yaml)',
      );
  }

  @override
  Future<int> run(ArgResults args, RunContext c) async {
    final String root = args['root'] != null
        // WHY: ArgResults typed accessor instead of a raw `args['k'] as T` cast (require_null_safe_json_access).
        ? p.normalize(p.absolute(args.option('root') ?? ''))
        : c.root;
    final bool useCache = c.useCache && args['cache'] == true;

    if (args['build-index'] == true) return _buildIndex(args, c, root);

    double? minSim;
    if (args['min-similarity'] != null) {
      minSim = double.tryParse('${args['min-similarity']}');
      if (minSim == null || minSim <= 0 || minSim > 1) {
        c.err.writeln(
          '--min-similarity needs a number in (0, 1], got "${args['min-similarity']}"',
        );
        return 2;
      }
    }
    var opts = LibMatchOptions.preset(
      LibMatchPreset.values.byName(args.option('preset') ?? ''),
    ).copyWith(
      similarity: minSim,
      includeUnproven: args['include-unproven'] == true,
      includeDiverges: args['diverges'] == true,
      includeLiteralChanged: args['literals'] == true,
    );
    opts = opts.copyWith(
      candidates: CandidateMode.values.byName(args.option('candidates') ?? ''),
      ulfLevels: (int.tryParse('${args['ulf-levels']}') ?? 2).clamp(1, 3),
    );
    final flutterFlag = args.option('flutter') ?? '';
    if (flutterFlag == 'yes') opts = opts.copyWith(allowFlutter: true);
    if (flutterFlag == 'no') opts = opts.copyWith(allowFlutter: false);

    String target = root;
    if (args.rest.isNotEmpty) {
      target = p.normalize(p.absolute(args.rest.first));
      if (!FileSystemEntity.isDirectorySync(target) &&
          !FileSystemEntity.isFileSync(target)) {
        c.err.writeln('Path not found: ${args.rest.first}');
        return 2;
      }
    }

    final load = await loadLibIndex(
      explicitIndex: args['index'] as String?,
      libDir: args['lib'] as String?,
      projectRoot: root,
      useCache: useCache,
    );
    final index = load.index;
    if (index == null) {
      c.err.writeln('Error: ${load.message}');
      return 2;
    }

    final runner = LibMatchRunner(
      root: root,
      index: index,
      options: opts,
      config: c.config,
      progress: c.progress,
      cancel: c.cancel,
      useCache: useCache,
      useGitignore: c.useGitignore,
    );
    final res = await runner.run(
      paths: p.equals(target, root) ? const <String>[] : <String>[target],
    );
    if (res.cancelled) return c.cancel?.reason == 'SIGINT' ? 130 : 143;

    var lib = <Map<String, dynamic>>[
      for (final f in res.findings)
        if (!c.config.ignoreRules.contains(f['ruleId']) &&
            ((f['confidence'] as num?) ?? 0) >= c.config.minConfidence)
          f,
    ];

    var suppressed = 0;
    var corroborated = 0;
    if (args['catalog-dedupe'] == true &&
        lib.isNotEmpty &&
        c.catalog.isNotEmpty) {
      final scan = await runScanAsync(
        ScanOptions(
          root: root,
          paths: p.equals(target, root) ? const <String>[] : <String>[target],
          config: c.config,
          jobs: c.jobs,
          useCache: useCache,
          useGitignore: c.useGitignore,
          cancel: c.cancel,
        ),
        c.catalog,
      );
      final m = mergeWithCatalog(<Map<String, dynamic>>[
        for (final f in scan.findings) f.toJson(),
      ], lib);
      lib = m.libFindings;
      suppressed = m.suppressed;
      corroborated = m.corroborated;
    }

    final deriveOut = args['derive-catalog'] as String?;
    if (deriveOut != null) {
      final entries = deriveCatalogEntries(index, res.findings);
      File(deriveOut)
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(
          '${_pretty.convert(<String, dynamic>{
                'version': 1,
                'source':
                    'saropa_scan libmatch --derive-catalog (candidates: review before adding to assets/catalog)',
                'entries': entries
              })}\n',
        );
      c.err.writeln(
        'Wrote ${entries.length} candidate catalog rule(s) to $deriveOut',
      );
    }

    final findings = <Finding>[for (final f in lib) Finding.fromJson(f)];
    final format = args.option('format') ?? '';
    if (format == 'json') {
      // Keep the extra `libmatch` evidence and `importSymbols` keys (the shared
      // Finding model has no slot for them).
      final doc = toJsonDocument(
        findings,
        root: root,
        filesScanned: res.files,
        resolve: resolveSummary(),
        libmatch: _tierSummary(lib, res),
      );
      doc['findings'] = lib;
      doc['libmatch'] = <String, dynamic>{
        'index': index.origin,
        'members': index.members.length,
        'pureDart': res.pureDart,
        'suppressedByCatalog': suppressed,
        'corroboratedCatalogFindings': corroborated,
        'flutterOnlyUtilsSuppressed': res.flutterSuppressed,
        'cachedFiles': res.cachedFiles,
        'hiddenNear': res.hiddenNear.length,
        'ownDefinitionsSkipped': res.selfSkipped,
      };
      c.out.writeln(_pretty.convert(doc));
    } else if (format == 'jsonl') {
      for (final f in lib) {
        c.out.writeln(jsonEncode(f));
      }
    } else {
      c.out.write(
        render(
          format,
          findings,
          root: root,
          filesScanned: res.files,
          textFooter: false,
        ),
      );
    }
    if (format == 'text') {
      final safe =
          lib.where((f) => (f['fix'] as Map?)?['safety'] == 'safe').length;
      final div =
          lib.where((f) => '${f['ruleId']}'.endsWith('.diverges')).length;
      c.out.writeln(
        'libmatch: ${findings.length} finding(s) in ${res.files} file(s): $safe proven safe, '
        '$div near-copy divergence(s), ${findings.length - safe - div} review'
        '${suppressed > 0 ? '; $suppressed already covered by the catalog ($corroborated corroborated)' : ''}'
        '${res.flutterSuppressed > 0 ? '; ${res.flutterSuppressed} Flutter-only util(s) not suggested for this pure-Dart project' : ''}'
        '${res.cachedFiles > 0 ? ' [${res.cachedFiles} cached]' : ''} (index: ${index.origin})',
      );
    }
    if (format == 'text' && res.hiddenNear.isNotEmpty) {
      c.out.writeln(
        '${res.hiddenNear.length} near matches hidden: use --preset loose',
      );
    }
    if (args['explain'] == true) {
      for (final r in res.rejects) {
        c.err.writeln('rejected ${r.rel}:${r.line} ${r.memberId}: ${r.reason}');
      }
    }
    return findings.isEmpty ? 0 : 1;
  }

  /// `summary.libmatch` for [lib] (the shown findings) of [res].
  Map<String, dynamic> _tierSummary(
    List<Map<String, dynamic>> lib,
    LibMatchRun res,
  ) {
    final near =
        lib.where((f) => (f['libmatch'] as Map?)?['tier'] == 'near').length;
    return libmatchSummary(
      exact: lib.length - near,
      near: near,
      dropped: res.hiddenNear.length + res.selfSkipped,
    );
  }

  Future<int> _buildIndex(ArgResults args, RunContext c, String root) async {
    String? lib = args['lib'] as String?;
    lib ??= isUtilPackage(root) ? p.join(root, 'lib') : installedUtilsLib(root);
    if (lib == null || !Directory(lib).existsSync()) {
      c.err.writeln(
        'Error: pass --lib <saropa_dart_utils/lib> (or run inside the package / a project depending on it)',
      );
      return 2;
    }
    final outPath = args['out'] as String? ??
        p.join((await defaultCatalogDir()).path, prebuiltIndexName);
    final d = writeLibIndexFile(
      lib,
      outPath,
      onProgress: (done, total, file) =>
          c.progress.advance('index', done, total, file: file),
    );
    c.out.writeln(
      'Wrote $outPath: ${d.members.length} members '
      '(${d.members.where((m) => m.matchable).length} matchable) from $lib [${d.libHash.substring(0, 12)}]',
    );
    return 0;
  }
}
