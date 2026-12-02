// Runs `scan` and `dupes` (compiled saropa_scan exe) over a fetched corpus, read-only
// (analysis is static; no package code is executed). Writes <outDir>/results.json.
// Usage: dart run corpus/run_corpus.dart --exe <saropa_scan> --corpus <dir> --catalog <dir>
//          --out <dir> [--timeout 300] [--max-kloc 100] [--parallel 3] [--only name,name]
// Exit: 0 when no crashes (exit>=2, timeout, uncaught exception text, or error events), 1 otherwise.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../bench/src/cli_args.dart';

Future<void> main(List<String> argv) async {
  final a = <String, String>{};
  for (var i = 0; i + 1 < argv.length; i += 2) {
    a[argv[i].replaceFirst('--', '')] = argv[i + 1];
  }
  final exe = a['exe']!,
      corpus = Directory(a['corpus']!),
      catalog = a['catalog']!;
  final out = Directory(a['out']!)..createSync(recursive: true);
  // tryParse-based helper: absent flag uses the default string, but a present
  // malformed value throws a clear ArgumentError instead of a FormatException.
  final timeout = Duration(
    seconds: parseIntArg('timeout', a['timeout'] ?? '300'),
  );
  final maxK = parseIntArg('max-kloc', a['max-kloc'] ?? '100');
  final parallel = parseIntArg('parallel', a['parallel'] ?? '3');
  final only = a['only']?.split(',').toSet();
  final dirs = corpus.listSync().whereType<Directory>().where((d) {
    final n = d.path.split('/').last;
    return only == null || only.any(n.startsWith);
  }).toList()..sort((x, y) => x.path.compareTo(y.path));

  final results = <Map<String, Object?>>[];
  var next = 0;
  Future<void> worker() async {
    while (next < dirs.length) {
      final d = dirs[next++];
      final name = d.path.split('/').last;
      final loc = _loc(d);
      if (loc / 1000 > maxK) {
        results.add({'pkg': name, 'loc': loc, 'skipped': 'over --max-kloc'});
        continue;
      }
      final r = <String, Object?>{'pkg': name, 'loc': loc};
      r['scan'] = await _run(
        exe,
        [
          'scan',
          d.path,
          '--catalog-dir',
          catalog,
          '--format',
          'json',
          '--no-cache',
          '--no-log',
          '--progress',
          'jsonl',
          '-j',
          '1',
          '--fail-on',
          'none',
        ],
        '${out.path}/$name.scan.json',
        timeout,
      );
      r['dupes'] = await _run(
        exe,
        [
          'dupes',
          d.path,
          '--format',
          'json',
          '--no-cache',
          '--progress',
          'jsonl',
          '-j',
          '1',
        ],
        '${out.path}/$name.dupes.json',
        timeout,
      );
      results.add(r);
      stdout.writeln(
        '${r['pkg']} loc=$loc scan=${_s(r['scan'])} dupes=${_s(r['dupes'])}',
      );
    }
  }

  await Future.wait(List.generate(parallel, (_) => worker()));
  results.sort((x, y) => '${x['pkg']}'.compareTo('${y['pkg']}'));
  File('${out.path}/results.json')
      .writeAsStringSync(const JsonEncoder.withIndent(' ').convert(results));
  final crashes = results
      .where(
        (r) => ['scan', 'dupes'].any((k) => (r[k] as Map?)?['crash'] == true),
      )
      .length;
  stdout.writeln('packages=${results.length} withCrash=$crashes');
  exit(crashes == 0 ? 0 : 1);
}

String _s(Object? m) => m is Map
    ? '${m['exit']}/${m['ms']}ms${m['crash'] == true ? '/CRASH' : ''}'
    : '-';

int _loc(Directory d) => d
    .listSync(recursive: true)
    .whereType<File>()
    .where((f) => f.path.endsWith('.dart'))
    .fold(0, (n, f) => n + f.readAsLinesSync().length);

Future<Map<String, Object?>> _run(
  String exe,
  List<String> args,
  String outFile,
  Duration timeout,
) async {
  final sw = Stopwatch()..start();
  final p = await Process.start(exe, args);
  final so = File(outFile).openWrite();
  final f1 = p.stdout.pipe(so);
  final err = StringBuffer();
  final f2 = p.stderr.transform(utf8.decoder).forEach(err.write);
  var timedOut = false;
  final code = await p.exitCode.timeout(
    timeout,
    onTimeout: () {
      timedOut = true;
      p.kill(ProcessSignal.sigkill);
      return -9;
    },
  );
  await Future.wait([f1, f2]).catchError((_) => <void>[]);
  final text = err.toString();
  var errors = 0;
  for (final l in LineSplitter.split(text)) {
    if (l.startsWith('{"event":"error"')) errors++;
    if (l.startsWith('{"event":"done"')) {
      errors += ((jsonDecode(l)['summary'] as Map)['errors'] as int?) ?? 0;
    }
  }
  final crash =
      timedOut ||
      code >= 2 ||
      errors > 0 ||
      text.contains('Unhandled exception');
  return {
    'exit': code,
    'ms': sw.elapsedMilliseconds,
    'crash': crash,
    if (timedOut) 'timeout': true,
    if (errors > 0) 'errorEvents': errors,
    if (crash)
      'stderrTail': text
          .split('\n')
          .where((l) => !l.startsWith('{"event":"progress"'))
          .take(12)
          .join('\n'),
  };
}
