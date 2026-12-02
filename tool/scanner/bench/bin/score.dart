/// Runs CloneRunner on an injected corpus and scores recall per operator.
///
///   dart run bench/bin/score.dart --dir /tmp/bench1
///       [--min-statements 6] [--min-occurrences 2] [--similarity 0.85]
///       [--gate T1=0.95,T2=0.8,T3=0.5] [--max-decoy-fp 0.1] [--json out.json]
///       [--preset strict|balanced|loose|exploratory]
///
/// Outcome per injection:
///   found    a cluster has a block covering >= 50% of the injected lines AND
///            a block overlapping the original (source) range
///   partial  same pairing, but the covering blocks span < 50% of the lines
///   misattr  the injected lines are in a cluster, but never with the source
///            (a clone of something else; the pair we planted was missed)
///   miss     not in any cluster
/// Decoys (statements stitched from unrelated functions) must NOT be in any
/// cluster; every decoy touched by a cluster is a false positive.
library;

import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:saropa_scan/src/clones/clones.dart';

import '../src/cli_args.dart';
import '../src/ulf_clusters.dart';

class Outcome {
  Outcome(this.entry, this.kind, this.cover);
  final Map<String, dynamic> entry;
  final String kind; // found | partial | misattr | miss
  final double cover;
}

bool _ov(CloneBlock b, int s, int e) =>
    b.range.startLine <= e && b.range.endLine >= s;

Future<(List<CloneCluster>, double)> _run(String root, ArgResults a) async {
  final sw = Stopwatch()..start();
  final engine = a['engine'] as String;
  if (engine.startsWith('ulf')) {
    // Strict tryParse helpers: `--engine ulfN` / flag typos fail with a clear
    // ArgumentError rather than a raw FormatException.
    final level = parseIntArg('engine', engine.substring(3));
    final c = ulfClusters(
      root,
      level: level,
      minTokens: parseIntArg('ulf-min-tokens', a['ulf-min-tokens'] as String?),
    );
    return (c, sw.elapsed.inMilliseconds / 1000);
  }
  final preset = a['preset'] as String?;
  // Product defaults (2 occurrences for substantial blocks, 3 for small ones);
  // a preset replaces them; explicit flags override either.
  var o = preset == null
      ? CloneOptions.defaults()
      : CloneOptions.preset(preset);
  o = o.copyWith(
    minStatements: preset == null
        ? parseIntArg('min-statements', a['min-statements'] as String?)
        : null,
    similarity: preset == null
        ? parseDoubleArg('similarity', a['similarity'] as String?)
        : null,
    minOccurrences: int.tryParse('${a['min-occurrences'] ?? ''}'),
    minOccurrencesLarge: int.tryParse('${a['min-occurrences-large'] ?? ''}'),
    minOccurrencesSmall: int.tryParse('${a['min-occurrences-small'] ?? ''}'),
  );
  final r = await CloneRunner(jobs: int.tryParse(a['jobs'] as String))
      .detectClusters(root: root, options: o);
  return (r.$1, sw.elapsed.inMilliseconds / 1000);
}

String _pct(int n, int d) =>
    d == 0 ? '   -  ' : '${(100 * n / d).toStringAsFixed(0).padLeft(4)}% ';

Future<void> main(List<String> argv) async {
  final p = ArgParser()
    ..addOption('dir', mandatory: true)
    ..addOption('min-statements', defaultsTo: '6')
    ..addOption(
      'min-occurrences',
      help: 'uniform requirement for both tiers (default: 2 large / 3 small)',
    )
    ..addOption(
      'min-occurrences-large',
      help: 'occurrences for substantial blocks (default 2)',
    )
    ..addOption(
      'min-occurrences-small',
      help: 'occurrences for small blocks (default 3)',
    )
    ..addOption('similarity', defaultsTo: '0.85')
    ..addOption('jobs', defaultsTo: '4')
    ..addOption(
      'engine',
      defaultsTo: 'classic',
      allowed: ['classic', 'ulf1', 'ulf2'],
      help: 'classic = CloneRunner; ulf1/ulf2 = UlfIndex.dupes at that level (bench/src/ulf_clusters.dart)',
    )
    ..addOption('ulf-min-tokens', defaultsTo: '20')
    ..addOption(
      'preset',
      help: 'strict|balanced|loose|exploratory (overrides the three knobs)',
    )
    ..addOption('gate', help: 'e.g. T1=0.95,T2=0.8 (fraction found+partial)')
    ..addOption('max-decoy-fp', defaultsTo: '1.0')
    ..addOption('json')
    ..addFlag('skip-baseline', negatable: false);
  final a = p.parse(argv);
  final dir = (a['dir'] as String);
  final truth =
      (jsonDecode(File('$dir/truth.json').readAsStringSync())
              as Map<String, dynamic>)['entries']
          as List;

  final (clusters, secs) = await _run('$dir/corpus', a);
  final byFile = <String, List<(CloneBlock, CloneCluster)>>{};
  for (final c in clusters) {
    for (final b in c.blocks) {
      byFile.putIfAbsent(b.file, () => []).add((b, c));
    }
  }

  final outcomes = <Outcome>[];
  final touched = <CloneCluster>{};
  for (final raw in truth) {
    final e = (raw as Map).cast<String, dynamic>();
    final tf = e['targetFile'] as String,
        ts = e['targetStart'] as int,
        te = e['targetEnd'] as int;
    final len = te - ts + 1;
    final covered = <int>{};
    final coveredStruct = <int>{}; // function / statement blocks only
    var any = false, partner = false;
    final partnerCovered = <int>{};
    for (final (b, c) in byFile[tf] ?? const <(CloneBlock, CloneCluster)>[]) {
      if (!_ov(b, ts, te)) continue;
      any = true;
      touched.add(c);
      for (
        var l = (b.range.startLine > ts ? b.range.startLine : ts);
        l <= (b.range.endLine < te ? b.range.endLine : te);
        l++
      ) {
        covered.add(l);
        if (b.kind != BlockKind.expression) coveredStruct.add(l);
      }
      if (e['decoy'] == true) continue;
      final hasSrc = c.blocks.any(
        (x) =>
            x.file == e['sourceFile'] &&
            _ov(x, e['sourceStart'] as int, e['sourceEnd'] as int),
      );
      if (hasSrc) {
        partner = true;
        for (
          var l = (b.range.startLine > ts ? b.range.startLine : ts);
          l <= (b.range.endLine < te ? b.range.endLine : te);
          l++
        ) {
          partnerCovered.add(l);
        }
      }
    }
    final String kind;
    double cover = 0;
    if (e['decoy'] == true) {
      // Expression fragments (10-80 tokens) legitimately recur; a decoy only
      // counts as a false positive when statement/function blocks cover it.
      cover = coveredStruct.length / len;
      kind = cover >= 0.5 ? 'fp' : (any ? 'frag' : 'ok');
    } else if (partner) {
      cover = partnerCovered.length / len;
      kind = cover >= 0.5 ? 'found' : 'partial';
    } else {
      kind = any ? 'misattr' : 'miss';
    }
    outcomes.add(Outcome(e, kind, cover));
  }

  final real = outcomes.where((o) => o.entry['decoy'] != true).toList();
  final decoys = outcomes.where((o) => o.entry['decoy'] == true).toList();

  final json = <String, dynamic>{};
  void table(String title, String Function(Outcome) key, List<String> order) {
    print('\n$title');
    print(
      '${'key'.padRight(26)}${'n'.padLeft(4)}  found partial misattr  miss  recall(found)  recall(found+partial)',
    );
    final groups = <String, List<Outcome>>{};
    for (final o in real) {
      groups.putIfAbsent(key(o), () => []).add(o);
    }
    final keys = [
      ...order.where(groups.containsKey),
      ...groups.keys.where((k) => !order.contains(k)),
    ];
    for (final k in keys) {
      final g = groups[k]!;
      int c(String s) => g.where((o) => o.kind == s).length;
      final f = c('found'), pa = c('partial');
      print(
        '${k.padRight(26)}${'${g.length}'.padLeft(4)}  ${'$f'.padLeft(5)} ${'$pa'.padLeft(7)} ${'${c('misattr')}'.padLeft(7)} ${'${c('miss')}'.padLeft(5)}  ${_pct(f, g.length).padLeft(13)}  ${_pct(f + pa, g.length).padLeft(21)}',
      );
      (json[title] ??= <String, dynamic>{})[k] = {
        'n': g.length,
        'found': f,
        'partial': pa,
        'misattr': c('misattr'),
        'miss': c('miss'),
      };
    }
  }

  print(
    'corpus: ${clusters.length} clusters, detect time ${secs.toStringAsFixed(1)}s, '
    'minStatements=${a['min-statements']} minOccurrences=${a['min-occurrences'] ?? '2 large / 3 small'} similarity=${a['similarity']}',
  );
  table(
    'By operator',
    (o) => '${o.entry['expected']} ${o.entry['operator']}',
    [],
  );
  table('By expected clone type', (o) => o.entry['expected'] as String, [
    'T1',
    'T2',
    'T3',
    'T4',
  ]);
  table('By granularity', (o) => o.entry['granularity'] as String, [
    'function',
    'block',
  ]);
  table(
    'By type x granularity',
    (o) => '${o.entry['expected']} ${o.entry['granularity']}',
    [],
  );

  {
    int rate(String g, String k) =>
        real.where((o) => o.entry['granularity'] == g && o.kind == k).length;
    final nb = real.where((o) => o.entry['granularity'] == 'block').length;
    final nf = real.where((o) => o.entry['granularity'] == 'function').length;
    final t3 = real.where((o) => o.entry['expected'] == 'T3').toList();
    print(
      '\nHeadline: run-level (block) found ${_pct(rate('block', 'found'), nb).trim()}, '
      'whole-function found ${_pct(rate('function', 'found'), nf).trim()}, '
      'T3 found ${_pct(t3.where((o) => o.kind == 'found').length, t3.length).trim()}',
    );
  }
  final fp = decoys.where((o) => o.kind == 'fp').length;
  final frag = decoys.where((o) => o.kind == 'frag').length;
  print(
    '\nDecoys (unrelated statements, must not cluster): ${decoys.length}; '
    'false positives (>=50% covered by statement/function blocks): $fp '
    '(${_pct(fp, decoys.length).trim()}); touched only by expression fragments: $frag',
  );
  json['decoys'] = {'n': decoys.length, 'fp': fp, 'fragmentOnly': frag};

  // Background: clusters in the injected corpus that do not touch any
  // injection, compared against the pristine baseline corpus.
  final bg = clusters.where((c) => !touched.contains(c)).toList();
  String sig(CloneCluster c) =>
      (c.blocks.map((b) => '${b.file}:${b.range.startLine}').toList()..sort())
          .join('|');
  if (!(a['skip-baseline'] as bool)) {
    final (base, bsecs) = await _run('$dir/baseline', a);
    final baseSigs = base.map(sig).toSet();
    final fresh = bg.where((c) => !baseSigs.contains(sig(c))).length;
    print(
      'Background (un-injected content): baseline has ${base.length} clusters '
      '(${bsecs.toStringAsFixed(1)}s); injected corpus has ${bg.length} untouched clusters, '
      '$fresh not present in baseline (injection side effects)',
    );
    json['background'] = {
      'baseline': base.length,
      'untouched': bg.length,
      'newVsBaseline': fresh,
    };
  }

  final misses = real.where((o) => o.kind != 'found').toList();
  File('$dir/misses.txt').writeAsStringSync(
    [
      for (final o in misses)
        '${o.kind.padRight(8)} ${o.entry['operator']} ${o.entry['granularity']} '
            'cover=${(o.cover * 100).toStringAsFixed(0)}% '
            '${o.entry['sourceFile']}:${o.entry['sourceStart']}-${o.entry['sourceEnd']} -> '
            '${o.entry['targetFile']}:${o.entry['targetStart']}-${o.entry['targetEnd']}',
    ].join('\n'),
  );
  print('Non-found injections listed in $dir/misses.txt');
  if (a['json'] != null) {
    File(a['json'] as String)
        .writeAsStringSync(const JsonEncoder.withIndent(' ').convert(json));
  }

  var failed = false;
  final gate = a['gate'] as String?;
  if (gate != null) {
    for (final kv in gate.split(',')) {
      final parts = kv.split('=');
      final g = real.where((o) => o.entry['expected'] == parts[0]).toList();
      final r = g.isEmpty
          ? 1.0
          : g.where((o) => o.kind == 'found' || o.kind == 'partial').length /
                g.length;
      // Gate threshold is CLI input (`key=0.9`); strict helper reports a
      // missing/malformed value clearly instead of RangeError/FormatException.
      final ok =
          r >=
          parseDoubleArg('gate', parts.length > 1 ? parts[1] : null);
      print(
        'GATE ${parts[0]} recall ${r.toStringAsFixed(2)} >= ${parts[1]}: ${ok ? 'ok' : 'FAIL'}',
      );
      failed |= !ok;
    }
  }
  if (decoys.isNotEmpty &&
      fp / decoys.length >
          parseDoubleArg('max-decoy-fp', a['max-decoy-fp'] as String?)) {
    print('GATE decoy false-positive rate FAIL');
    failed = true;
  }
  if (failed) exit(1);
}
