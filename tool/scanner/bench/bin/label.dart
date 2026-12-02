/// Samples detector findings from real repositories into a worksheet for human
/// precision labelling (protocol: plans/scanner/dupes/09_evaluation.md section 4,
/// plans/scanner/dupes/10_library_match_eval.md).
///
///   dart run bench/bin/label.dart --out /tmp/ws1 [--n 100] [--seed 1]
///       [--repos /home/user/saropa/saropa_lints,/home/user/saropa/saropa_drift_advisor]
///       [--detector scan|libmatch] [--cmd '...'] [--exe path]
///       [--from-json name=findings.json,...]    reuse earlier detector output instead of running
///       [--carry old_ws.json,...]               carry verdicts forward by finding signature
///
/// Writes OUT.json (machine readable) and OUT.md (edit the `verdict:` lines). Sampling is
/// stratified by tier x similarity bucket x size bucket and is deterministic for a seed.
/// Read-only on the repositories.
///
/// Verdicts: accept | accept-edit | real-but-skip | false.
/// Reason codes for real-but-skip / false: boilerplate, getter-chain, test-fixture, generated,
/// intentionally-parallel, wrong-member, wrong-params, behaviour-differs, other.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:args/args.dart';
import 'package:crypto/crypto.dart';

import '../src/cli_args.dart';
import '../src/detector_io.dart';

String simBucket(double? s) {
  if (s == null) return 'na';
  if (s < 0.7) return '<0.70';
  if (s < 0.8) return '0.70-0.79';
  if (s < 0.9) return '0.80-0.89';
  if (s < 0.95) return '0.90-0.94';
  return '>=0.95';
}

String sizeBucket(int n) {
  if (n <= 1) return '1';
  if (n <= 4) return '2-4';
  if (n <= 9) return '5-9';
  if (n <= 24) return '10-24';
  return '25+';
}

String _sig(String repo, Finding f) {
  final body = f.snippet.replaceAll(RegExp(r'\s+'), '');
  return sha1
      .convert(utf8.encode('$repo|${f.file}|${f.ruleId}|${f.member}|$body'))
      .toString()
      .substring(0, 12);
}

String _snippetFrom(String repoDir, Finding f) {
  final file = File('$repoDir/${f.file}');
  if (!file.existsSync()) return f.snippet;
  final lines = file.readAsLinesSync();
  final a = max(1, f.startLine - 1),
      b = min(lines.length, min(f.endLine + 1, f.startLine + 40));
  final out = <String>[];
  for (var i = a; i <= b; i++) {
    final mark = i >= f.startLine && i <= f.endLine ? '>' : ' ';
    out.add('$mark ${i.toString().padLeft(4)} ${lines[i - 1]}');
  }
  return out.join('\n');
}

Future<void> main(List<String> argv) async {
  final p = ArgParser()
    ..addOption('out', mandatory: true)
    ..addOption('n', defaultsTo: '100')
    ..addOption('seed', defaultsTo: '1')
    ..addOption(
      'repos',
      defaultsTo:
          '/home/user/saropa/saropa_lints,/home/user/saropa/saropa_drift_advisor',
    )
    ..addOption('detector', defaultsTo: 'scan', allowed: ['scan', 'libmatch'])
    ..addOption('cmd')
    ..addOption('exe')
    ..addOption('from-json')
    ..addOption('carry');
  final a = p.parse(argv);
  // Strict tryParse helpers: bad flag values throw a clear ArgumentError.
  final n = parseIntArg('n', a['n'] as String?);
  final seed = parseIntArg('seed', a['seed'] as String?);
  final sc = resolveScanner(a['exe'] as String?);
  final repos =
      (a['repos'] as String).split(',').where((s) => s.isNotEmpty).toList();
  final fromJson = <String, String>{
    for (final kv in (a['from-json'] as String? ?? '').split(','))
      if (kv.contains('=')) kv.split('=')[0]: kv.split('=')[1],
  };

  final all = <Map<String, dynamic>>[];
  for (final repo in repos) {
    final name = repo.split('/').where((s) => s.isNotEmpty).last;
    List<Finding> findings;
    if (fromJson.containsKey(name)) {
      final j = jsonDecode(File(fromJson[name]!).readAsStringSync());
      final list = j is List ? j : (j as Map)['findings'] as List;
      findings = [
        for (final f in list) Finding((f as Map).cast<String, dynamic>()),
      ];
    } else {
      final cmd = a['cmd'] != null
          ? splitCommand(a['cmd'] as String)
          : [
              ...sc.prefix,
              a['detector'] as String,
              '--format',
              'json',
              if (a['detector'] == 'scan') ...['--no-log', '--no-cache'],
            ];
      stdout.writeln('running ${cmd.join(' ')} on $repo ...');
      final r = await runDetector(cmd, repo, workDir: sc.workDir);
      if (!r.ok) {
        stderr.writeln('detector failed on $name: ${r.error}');
        exit(2);
      }
      findings = r.findings;
      stdout.writeln(
        '  ${findings.length} findings in ${r.seconds.toStringAsFixed(1)}s',
      );
    }
    for (final f in findings) {
      all.add({
        'repo': name,
        'repoDir': repo,
        'file': f.file,
        'startLine': f.startLine,
        'endLine': f.endLine,
        'ruleId': f.ruleId,
        'member': f.member,
        'tier': f.safety ?? 'none',
        'similarity': f.similarity,
        'size': f.size,
        'simBucket': simBucket(f.similarity),
        'sizeBucket': sizeBucket(f.size),
        'message': f.message,
        'replacement': f.newTexts.isEmpty ? '' : f.newTexts.first,
        'imports': f.imports,
        'sig': _sig(name, f),
        '_f': f,
      });
    }
  }
  if (all.isEmpty) {
    stderr.writeln('no findings to sample');
    exit(2);
  }

  // stratified sample: round-robin over strata, seeded shuffle inside each
  final rng = Random(seed);
  final strata = <String, List<Map<String, dynamic>>>{};
  for (final f in all) {
    strata
        .putIfAbsent(
          '${f['tier']}|${f['simBucket']}|${f['sizeBucket']}',
          () => [],
        )
        .add(f);
  }
  final keys = strata.keys.toList()..sort();
  for (final k in keys) {
    strata[k]!.sort(
      (x, y) => (x['sig'] as String).compareTo(y['sig'] as String),
    );
    strata[k]!.shuffle(rng);
  }
  final picked = <Map<String, dynamic>>[];
  final seen = <String>{};
  var progressed = true;
  while (picked.length < n && progressed) {
    progressed = false;
    for (final k in keys) {
      if (picked.length >= n) break;
      final l = strata[k]!;
      while (l.isNotEmpty && seen.contains(l.last['sig'])) {
        l.removeLast();
      }
      if (l.isEmpty) continue;
      final f = l.removeLast();
      seen.add(f['sig'] as String);
      picked.add(f);
      progressed = true;
    }
  }
  picked.sort((x, y) {
    final c = (x['repo'] as String).compareTo(y['repo'] as String);
    return c != 0 ? c : (x['file'] as String).compareTo(y['file'] as String);
  });

  // carry labels forward
  final carried = <String, Map<String, dynamic>>{};
  for (final path
      in (a['carry'] as String? ?? '').split(',').where((s) => s.isNotEmpty)) {
    final j = jsonDecode(File(path).readAsStringSync()) as Map<String, dynamic>;
    for (final e in j['findings'] as List) {
      final m = (e as Map).cast<String, dynamic>();
      if ((m['verdict'] as String? ?? '').isNotEmpty)
        carried[m['sig'] as String] = m;
    }
  }

  var i = 0;
  final rows = <Map<String, dynamic>>[];
  for (final f in picked) {
    i++;
    final id = 'F${i.toString().padLeft(3, '0')}';
    final fi = f['_f'] as Finding;
    final old = carried[f['sig']];
    rows.add({
      'id': id,
      'finding':
          '${f['ruleId']}${f['member'] != null ? ' -> ${f['member']}' : ''} @ ${f['repo']}/${f['file']}:${f['startLine']}-${f['endLine']}',
      'snippet': _snippetFrom(f['repoDir'] as String, fi),
      'verdict': old?['verdict'] ?? '',
      'reason': old?['reason'] ?? '',
      'note': old?['note'] ?? '',
      for (final k in [
        'repo',
        'file',
        'startLine',
        'endLine',
        'ruleId',
        'member',
        'tier',
        'similarity',
        'size',
        'simBucket',
        'sizeBucket',
        'message',
        'replacement',
        'imports',
        'sig',
      ])
        k: f[k],
    });
  }
  final out = a['out'] as String;
  File('$out.json').writeAsStringSync(
    const JsonEncoder.withIndent(' ').convert({
      'version': 1,
      'seed': seed,
      'detector': a['detector'],
      'population': all.length,
      'findings': rows,
    }),
  );

  final md = StringBuffer()
    ..writeln('# Precision labelling worksheet')
    ..writeln()
    ..writeln(
      'Population ${all.length} findings, sample ${rows.length}, seed $seed. For each finding fill',
    )
    ..writeln(
      '`verdict` with one of `accept` (apply as suggested), `accept-edit` (right idea, needs edits),',
    )
    ..writeln(
      '`real-but-skip` (genuine duplicate, not worth replacing), `false` (not a duplicate / wrong member).',
    )
    ..writeln(
      'Optional `reason` for real-but-skip / false: boilerplate, getter-chain, test-fixture, generated,',
    )
    ..writeln(
      'intentionally-parallel, wrong-member, wrong-params, behaviour-differs, other.',
    )
    ..writeln('Do not edit the HTML comment lines (calibrate.dart reads them).')
    ..writeln();
  for (final r in rows) {
    md
      ..writeln('---')
      ..writeln()
      ..writeln('### ${r['id']}  ${r['finding']}')
      ..writeln(
        '<!-- ${jsonEncode({
              'id': r['id'],
              'sig': r['sig'],
              'tier': r['tier'],
              'similarity': r['similarity'],
              'size': r['size'],
              'rule': r['ruleId'],
              'repo': r['repo']
            })} -->',
      )
      ..writeln()
      ..writeln(
        'tier `${r['tier']}`, similarity ${r['similarity'] ?? 'n/a'}, ${r['size']} line(s)',
      )
      ..writeln()
      ..writeln('```dart')
      ..writeln(r['snippet'])
      ..writeln('```');
    if ((r['replacement'] as String).isNotEmpty) {
      md
        ..writeln()
        ..writeln(
          'Suggested replacement: `${(r['replacement'] as String).replaceAll('\n', ' ')}`'
          '${(r['imports'] as List).isEmpty ? '' : ' (import ${(r['imports'] as List).join(', ')})'}',
        );
    }
    if ((r['message'] as String).isNotEmpty)
      md
        ..writeln()
        ..writeln('> ${(r['message'] as String).replaceAll('\n', ' ')}');
    md
      ..writeln()
      ..writeln('**verdict:** ${r['verdict']}')
      ..writeln('**reason:** ${r['reason']}')
      ..writeln('**note:** ${r['note']}')
      ..writeln();
  }
  File('$out.md').writeAsStringSync(md.toString());
  final byTier = <String, int>{};
  for (final r in rows) {
    byTier['${r['tier']}'] = (byTier['${r['tier']}'] ?? 0) + 1;
  }
  stdout.writeln(
    'wrote $out.json and $out.md: ${rows.length} of ${all.length} findings '
    '(${byTier.entries.map((e) => '${e.key}=${e.value}').join(' ')}), '
    '${strata.length} strata, ${carried.length} labels carried',
  );
}
