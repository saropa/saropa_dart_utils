/// `saropa_scan explain-cluster <id>`: why are these blocks one cluster?
library;

import 'dart:io';

import 'package:args/args.dart';
import 'package:path/path.dart' as p;

import '../clones/clone_models.dart';
import '../clones/clone_runner.dart';
import '../config.dart';
import '../discovery.dart';
import '../explain/explain.dart';
import '../runner_api.dart';
import 'diag_common.dart';

class ExplainClusterCommand implements SubcommandRunner {
  @override
  String get name => 'explain-cluster';
  @override
  String get description =>
      'Explain why code blocks were grouped as one duplicate cluster: explain-cluster <id>';

  @override
  void configure(ArgParser parser) {
    addDiagFlags(parser);
    parser
      ..addOption(
        'min-statements',
        defaultsTo: '6',
        help: 'Minimum statements per block (statements)',
      )
      ..addOption(
        'min-occurrences',
        defaultsTo: '3',
        help: 'Minimum copies per cluster (count)',
      )
      ..addOption(
        'similarity',
        defaultsTo: '0.85',
        help: 'Near-duplicate threshold (0-1)',
      );
  }

  @override
  Future<int> run(ArgResults args, RunContext c) async {
    final json = args['json'] == true;
    if (args.rest.isEmpty) {
      c.err.writeln(
        'Usage: saropa_scan explain-cluster <id> [--min-statements N --min-occurrences N --similarity X] [--json]',
      );
      return 2;
    }
    final id = args.rest.first;
    // WHY: ArgResults typed accessor instead of a raw `args['k'] as T` cast (require_null_safe_json_access).
    final minSt = int.tryParse(args.option('min-statements') ?? '');
    final minOcc = int.tryParse(args.option('min-occurrences') ?? '');
    final sim = double.tryParse(args.option('similarity') ?? '');
    if (minSt == null || minOcc == null || sim == null) {
      c.err.writeln(
        '--min-statements/--min-occurrences must be integers and --similarity a number.',
      );
      return 2;
    }
    final root = p.normalize(p.absolute((args['root'] as String?) ?? c.root));
    if (!Directory(root).existsSync()) {
      c.err.writeln('Root not found: $root');
      return 2;
    }
    // BUG FIX: with `--root` pointing elsewhere, the context config belongs to
    // the launch directory, so excludes (and excludeWorktrees) of the target
    // project were silently ignored. Load the target's own config instead and
    // re-apply the CLI `--exclude`/`--exclude-from` globs: they are the context
    // excludes that the launch directory's own file config does not contain.
    // (Runner commands have no `--config` option, so no path is lost.)
    final cfg = p.equals(root, c.root) ? c.config : _retarget(c, root);
    final errs = <String>[];
    final files = walkDartFiles(
      root: root,
      starts: <String>[root],
      excludes: GlobSet(<String>[
        ...defaultCloneExcludes,
        ...cfg.exclude,
        if (cfg.lowPriorityMode != 'normal') ...cfg.lowPriority,
      ]),
      useGitignore: c.useGitignore,
      // Honour the opt-in worktree exclusion from config.
      excludeWorktrees: cfg.excludeWorktrees,
      errors: errs,
    );
    final (clusters, units) = await CloneRunner(jobs: c.jobs).detectClusters(
      root: root,
      files: files,
      minStatements: minSt,
      minOccurrences: minOcc,
      similarity: sim,
      isCancelled: () => c.cancel?.isCancelled ?? false,
    );
    final hits = clusters
        .where((k) => k.id == id || (id.length >= 4 && k.id.startsWith(id)))
        .toList();
    if (hits.length != 1) {
      final sample = clusters.take(10).map((k) => k.id).join(', ');
      c.err.writeln(
        hits.isEmpty
            ? 'No cluster "$id" among ${clusters.length} cluster(s) with --min-statements $minSt --min-occurrences $minOcc '
                '--similarity $sim. Ids are only stable for identical options.${sample.isEmpty ? '' : ' Known: $sample'}'
            : 'Id prefix "$id" is ambiguous (${hits.map((k) => k.id).join(', ')}).',
      );
      return 2;
    }
    final cl = hits.single;
    final first = cl.blocks.first;
    List<String> toks(CloneBlock b) {
      final u = units[b.file];
      if (u == null) return const <String>[];
      return <String>[
        for (var i = b.tokStart; i < b.tokEnd && i < u.tokens.length; i++)
          u.tokens[i].exact,
      ];
    }

    final base = toks(first);
    final members = <Map<String, dynamic>>[];
    final text = StringBuffer()
      ..writeln(
        'cluster ${cl.id}: ${cl.nearMiss ? 'near-duplicate' : 'duplicate'} x${cl.occurrences} in '
        '${cl.distinctFiles} file(s), block kind ${first.kind.name}, cluster similarity '
        '${(cl.similarity * 100).toStringAsFixed(1)}%',
      );
    for (var i = 0; i < cl.blocks.length; i++) {
      final b = cl.blocks[i];
      final al = alignTexts(base, toks(b));
      final holes = al.inferredHoles;
      final exactEq = b.exactHash == first.exactHash;
      final structEq = b.structHash == first.structHash;
      members.add(<String, dynamic>{
        'file': b.file,
        'range': b.range.toJson(),
        'tokens': b.tokenCount,
        'exactHashEqualToFirst': exactEq,
        'structHashEqualToFirst': structEq,
        'similarity': al.similarity,
        'matchedTokens': al.matched,
        'diffCount': al.diffs.length,
        'byCause': <String, int>{
          for (final e in al.byCause.entries) e.key.name: e.value,
        },
        'inferredHoles': holes,
        'aboveThreshold': al.similarity >= sim,
      });
      text.writeln(
        '  [${i + 1}] ${b.file}:${b.range}${i == 0 ? '  (reference)' : ''}',
      );
      if (i > 0) {
        text
          ..writeln('      ${al.explainSimilarity()}')
          ..writeln(
            '      ladder: exact-hash ${_ok(exactEq)}, struct-hash ${_ok(structEq)}, '
            'alignment >= $sim ${_ok(al.similarity >= sim)}',
          );
        for (final h in holes.entries.take(8)) {
          text.writeln('      hole candidate: ${h.key} (x${h.value})');
        }
        for (final d in al.diffs.take(5)) {
          text.writeln('      diff: $d');
        }
      }
    }
    final sug = cl.suggestion;
    if (sug != null) text.writeln('  suggestion: ${sug.signature}');
    if (json) {
      writeJson(c.out, <String, dynamic>{
        'id': cl.id,
        'nearMiss': cl.nearMiss,
        'occurrences': cl.occurrences,
        'files': cl.distinctFiles,
        'similarity': cl.similarity,
        'options': <String, dynamic>{
          'minStatements': minSt,
          'minOccurrences': minOcc,
          'similarity': sim,
        },
        'members': members,
        if (sug != null) 'suggestion': sug.toJson(),
      });
    } else {
      c.out.write(text);
    }
    return 0;
  }
}

String _ok(bool b) => b ? 'ok' : 'FAIL';

/// Config of the `--root` project plus the CLI excludes carried by [c].
///
/// CLI excludes are the context globs missing from the launch directory's own
/// file config; they are appended so `--exclude` still applies to the target.
ScanConfig _retarget(RunContext c, String root) {
  final launchGlobs = ScanConfig.load(c.root).exclude.toSet();
  final cliGlobs = c.config.exclude.where((g) => !launchGlobs.contains(g));
  final target = ScanConfig.load(root);
  return target.copyWith(exclude: <String>[...target.exclude, ...cliGlobs]);
}
