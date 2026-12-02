/// Scores a detector on the library-duplication benchmark built by
/// `inject_lib.dart`.
///
///   dart run bench/bin/score_lib.dart --dir /tmp/libbench
///       [--detector both|libmatch|scan]      default both (libmatch skipped if absent)
///       [--cmd 'path/to/exe libmatch --format json {root}']  overrides the libmatch command
///       [--exe path/to/compiled/saropa_scan]  default: dart run bin/saropa_scan.dart
///       [--gate recall=0.5,call=0.8,decoy-precision=0.95,critical=0,time=120,recall.rename=0.7]
///       [--json out.json]
///
/// Per entry the detector's findings are matched by file + line overlap with the injected region.
///   located         some finding overlaps the region
///   member-correct  the finding names the right library member (same `member`, or the suggested
///                   import is the member's library file)
///   call-correct    a suggested replacement equals the expected call modulo whitespace
/// `expect: match` entries are reproductions that behave like the library member; `expect:
/// diverge` entries (literal changed, guard removed) must be reported but not as `safe`;
/// decoys must produce no finding. A `safe` finding that is wrong (wrong member or call on a
/// match entry, anything on a diverge entry or decoy) is a CRITICAL error.
library;

import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';

import '../src/cli_args.dart';
import '../src/detector_io.dart';

class Entry {
  Entry(this.j)
    : id = j['id'] as String,
      file = j['file'] as String,
      start = j['startLine'] as int,
      end = j['endLine'] as int,
      op = j['operator'] as String,
      type = j['type'] as String,
      expect = j['expect'] as String,
      member = (j['member'] as Map).cast<String, dynamic>(),
      import = j['import'] as String,
      call = j['expectedCall'] as String;
  final Map<String, dynamic> j;
  final String id, file, op, type, expect, import, call;
  final int start, end;
  final Map<String, dynamic> member;
  bool get isDecoy => expect == 'none';
  String get memberId => member['id'] as String;
  String get memberName => member['name'] as String;
}

class Result {
  Result(this.entry);
  final Entry entry;
  final List<Finding> hits = [];
  Finding? best;
  bool located = false, memberOk = false, callOk = false;
  bool flagged = false; // diverge entries: reported and not safe
  bool critical = false;
  String criticalWhy = '';
}

bool _memberMatches(Finding f, Entry e) {
  final m = f.member;
  if (m != null && m.isNotEmpty) {
    if (m == e.memberId) return true;
    final tail = m.contains('#') ? m.substring(m.indexOf('#') + 1) : m;
    final want = (e.member['container'] as String).isEmpty
        ? e.memberName
        : '${e.member['container']}.${e.memberName}';
    if (tail == want || tail == e.memberName && !m.contains('.')) {
      final lib = m.contains('#') ? m.substring(0, m.indexOf('#')) : '';
      return lib.isEmpty ||
          e.memberId.startsWith(lib) ||
          e.import.endsWith(lib);
    }
    return false;
  }
  // No member id (catalog findings): the rule id must end with the member name. The import alone is
  // not evidence (every barrel-exported member shares the same import).
  return f.ruleId.split('.').last.replaceAll(RegExp(r'\(.*$'), '') ==
      e.memberName;
}

Result _score(Entry e, List<Finding> inFile) {
  final r = Result(e);
  for (final f in inFile) {
    if (f.startLine <= e.end && f.endLine >= e.start) r.hits.add(f);
  }
  r.located = r.hits.isNotEmpty;
  if (!r.located) return r;
  // prefer a finding that is member-correct and call-correct
  int rank(Finding f) {
    final m = _memberMatches(f, e);
    final c = f.newTexts.any((t) => callMatches(t, e.call));
    return (m ? 2 : 0) + (c ? 1 : 0);
  }

  final sorted = [...r.hits]..sort((a, b) => rank(b).compareTo(rank(a)));
  r.best = sorted.first;
  if (e.isDecoy) {
    if (r.hits.any((f) => f.isSafe)) {
      r.critical = true;
      r.criticalWhy = 'safe finding on decoy';
    }
    return r;
  }
  r.memberOk = _memberMatches(r.best!, e);
  r.callOk = r.best!.newTexts.any((t) => callMatches(t, e.call));
  if (e.expect == 'diverge') {
    r.flagged = r.hits.any((f) => !f.isSafe || f.diverges);
    if (r.hits.any((f) => f.isSafe && !f.diverges)) {
      r.critical = true;
      r.criticalWhy = 'safe finding on semantically different code';
    }
  } else {
    for (final f in r.hits) {
      if (!f.isSafe) continue;
      final m = _memberMatches(f, e);
      final c = f.newTexts.any((t) => callMatches(t, e.call));
      if (!m || !c) {
        r.critical = true;
        r.criticalWhy = !m
            ? 'safe finding with the wrong member'
            : 'safe finding with the wrong call';
      }
    }
  }
  return r;
}

String _pct(num n, num d) =>
    d == 0 ? '   - ' : '${(100 * n / d).toStringAsFixed(0).padLeft(3)}%';

Map<String, dynamic> _evaluate(
  String name,
  RunResult run,
  List<Entry> entries,
  String dir,
  bool quiet, {
  String? label,
}) {
  final byFile = <String, List<Finding>>{};
  for (final f in run.findings) {
    byFile.putIfAbsent(f.file, () => []).add(f);
  }
  final results = [
    for (final e in entries) _score(e, byFile[e.file] ?? const []),
  ];
  final dups = results.where((r) => !r.entry.isDecoy).toList();
  final match = dups.where((r) => r.entry.expect == 'match').toList();
  final div = dups.where((r) => r.entry.expect == 'diverge').toList();
  final decoys = results.where((r) => r.entry.isDecoy).toList();

  final out = <String, dynamic>{
    'detector': name,
    'command': run.command.join(' '),
    'seconds': run.seconds,
    'findings': run.findings.length,
  };
  final buf = StringBuffer();
  void p(String s) => buf.writeln(s);

  p(
    '\n=== $name: ${run.findings.length} findings in ${run.seconds.toStringAsFixed(1)}s ===',
  );
  p(
    '${'operator'.padRight(18)}${'type'.padRight(5)}${'n'.padLeft(4)} ${'located'.padLeft(8)} ${'member'.padLeft(7)} ${'call'.padLeft(6)}  safe  review  critical',
  );
  final ops = <String>[];
  for (final r in dups) {
    if (!ops.contains(r.entry.op)) ops.add(r.entry.op);
  }
  final opJson = <String, dynamic>{};
  void row(String label, String type, List<Result> g, {bool diverge = false}) {
    final loc = g.where((r) => r.located).length;
    final mem = g.where((r) => r.memberOk).length;
    final call = g.where((r) => r.callOk).length;
    final safe = g.where((r) => r.best?.isSafe == true).length;
    final rev = g
        .where((r) => r.best != null && r.best!.isSafe == false)
        .length;
    final crit = g.where((r) => r.critical).length;
    p(
      '${label.padRight(18)}${type.padRight(5)}${'${g.length}'.padLeft(4)} ${_pct(loc, g.length).padLeft(8)} ${_pct(mem, g.length).padLeft(7)} ${_pct(call, g.length).padLeft(6)}  ${'$safe'.padLeft(4)}  ${'$rev'.padLeft(6)}  ${'$crit'.padLeft(8)}'
      '${diverge ? '   (diverge: flagged ${g.where((r) => r.flagged).length})' : ''}',
    );
    opJson[label] = {
      'n': g.length,
      'located': loc,
      'memberCorrect': mem,
      'callCorrect': call,
      'safe': safe,
      'review': rev,
      'critical': crit,
      if (diverge) 'flagged': g.where((r) => r.flagged).length,
    };
  }

  for (final op in ops) {
    final g = dups.where((r) => r.entry.op == op).toList();
    row(op, g.first.entry.type, g, diverge: g.first.entry.expect == 'diverge');
  }
  p('--');
  for (final t in ['T1', 'T2', 'T3', 'T4']) {
    final g = match.where((r) => r.entry.type == t).toList();
    if (g.isNotEmpty) row('match $t', t, g);
  }
  row('ALL match', '', match);
  row('ALL diverge', '', div, diverge: true);
  // by library category
  p('-- by library category (match entries)');
  final cats = {
    for (final r in match) r.entry.member['category'] as String,
  }.toList()..sort();
  final catJson = <String, dynamic>{};
  for (final c in cats) {
    final g = match.where((r) => r.entry.member['category'] == c).toList();
    final mem = g.where((r) => r.memberOk).length;
    p(
      '  ${c.padRight(14)} n=${g.length.toString().padLeft(3)} member-correct ${_pct(mem, g.length)}',
    );
    catJson[c] = {'n': g.length, 'memberCorrect': mem};
  }

  final fp = decoys.where((r) => r.located).length;
  final fpSafe = decoys.where((r) => r.critical).length;
  p(
    '\nDecoys: ${decoys.length}; flagged (false positive): $fp (${_pct(fp, decoys.length).trim()}); flagged as safe: $fpSafe',
  );
  final decoyJson = <String, dynamic>{};
  for (final k in {for (final r in decoys) r.entry.op}) {
    final g = decoys.where((r) => r.entry.op == k).toList();
    final n = g.where((r) => r.located).length;
    p(
      '  ${k.padRight(18)} n=${g.length.toString().padLeft(3)} false positives $n',
    );
    decoyJson[k] = {'n': g.length, 'fp': n};
  }

  // finding-level precision
  var tpF = 0, fpF = 0, stray = 0;
  for (final f in run.findings) {
    final es = entries.where(
      (e) => e.file == f.file && f.startLine <= e.end && f.endLine >= e.start,
    );
    if (es.isEmpty) {
      stray++;
    } else if (es.every((e) => e.isDecoy)) {
      fpF++;
    } else {
      tpF++;
    }
  }
  p(
    'Findings: $tpF on duplicates, $fpF on decoys, $stray outside any case '
    '(precision ${_pct(tpF, run.findings.length).trim()})',
  );

  // safety-tier calibration
  p('\nSafety-tier calibration (best finding per entry that has a finding):');
  final tiers = <String, List<bool>>{};
  for (final r in results.where((r) => r.best != null)) {
    final tier = r.best!.safety ?? 'none';
    final correct =
        !r.entry.isDecoy &&
        r.memberOk &&
        (r.entry.expect == 'diverge' || r.callOk || r.best!.newTexts.isEmpty);
    tiers.putIfAbsent(tier, () => []).add(correct);
  }
  final tierJson = <String, dynamic>{};
  for (final t in tiers.keys) {
    final g = tiers[t]!;
    final ok = g.where((x) => x).length;
    p(
      '  ${t.padRight(8)} n=${g.length.toString().padLeft(3)} correct ${_pct(ok, g.length)}  wrong ${g.length - ok}',
    );
    tierJson[t] = {'n': g.length, 'correct': ok};
  }
  final crit = results.where((r) => r.critical).toList();
  // A `safe` finding that names another library member may still be a valid alternative
  // (the library has overlapping members); those are reported separately as "suspect".
  final critSuspect = crit
      .where((r) => r.criticalWhy.contains('wrong member'))
      .length;
  p(
    'CRITICAL errors (wrong finding labelled safe): ${crit.length} '
    '(definite ${crit.length - critSuspect}, wrong-member suspects ${critSuspect})',
  );
  for (final r in crit.take(10)) {
    p('  ${r.entry.id} ${r.entry.op} ${r.entry.memberId}: ${r.criticalWhy}');
  }

  final located = match.where((r) => r.located).length;
  final memberOk = match.where((r) => r.memberOk).length;
  final callOk = match.where((r) => r.callOk).length;
  p(
    '\nSummary: recall(member-correct) ${_pct(memberOk, match.length).trim()} '
    '(located ${_pct(located, match.length).trim()}), call-correct among member-correct '
    '${_pct(callOk, memberOk).trim()}, decoy precision ${_pct(decoys.length - fp, decoys.length).trim()}',
  );

  out
    ..['recall'] = match.isEmpty ? 0.0 : memberOk / match.length
    ..['located'] = match.isEmpty ? 0.0 : located / match.length
    ..['call'] = memberOk == 0 ? 0.0 : callOk / memberOk
    ..['decoyPrecision'] = decoys.isEmpty
        ? 1.0
        : (decoys.length - fp) / decoys.length
    ..['decoyFalsePositives'] = fp
    ..['critical'] = crit.length
    ..['criticalDefinite'] = crit.length - critSuspect
    ..['divergeFlagged'] = div.isEmpty
        ? 0.0
        : div.where((r) => r.flagged).length / div.length
    ..['findingPrecision'] = run.findings.isEmpty
        ? 1.0
        : tpF / run.findings.length
    ..['strayFindings'] = stray
    ..['byOperator'] = opJson
    ..['byCategory'] = catJson
    ..['decoys'] = decoyJson
    ..['tiers'] = tierJson
    ..['entries'] = {
      'match': match.length,
      'diverge': div.length,
      'decoys': decoys.length,
    };
  // Per-entry detail for `compare_lib.dart` (recall by util area, never-found work queue).
  File('$dir/detail_${label ?? name}.json').writeAsStringSync(
    jsonEncode(<String, dynamic>{
      'detector': label ?? name,
      'seconds': run.seconds,
      'entries': [
        for (final r in results)
          <String, dynamic>{
            'id': r.entry.id,
            'op': r.entry.op,
            'type': r.entry.type,
            'expect': r.entry.expect,
            'member': r.entry.memberId,
            'category': r.entry.member['category'],
            'file': r.entry.file,
            'start': r.entry.start,
            'end': r.entry.end,
            'located': r.located,
            'memberOk': r.memberOk,
            'callOk': r.callOk,
            'safety': r.best?.safety,
            'rule': r.best?.ruleId,
            'tier': (r.best?.raw['libmatch'] as Map?)?['tier'],
            'critical': r.critical,
            'criticalWhy': r.criticalWhy,
            'decoy': r.entry.isDecoy,
            'hitRules': [for (final f in r.hits) '${f.ruleId}:${f.safety}'],
          },
      ],
    }),
  );
  File('$dir/misses_lib_$name.txt').writeAsStringSync(
    [
      for (final r in dups.where((r) => !r.memberOk))
        '${r.entry.id} ${r.entry.op.padRight(16)} ${r.located ? 'wrong-member' : 'miss'} '
            '${r.entry.memberId} ${r.entry.file}:${r.entry.start}-${r.entry.end}',
    ].join('\n'),
  );
  if (!quiet) stdout.write(buf);
  return out;
}

Future<void> main(List<String> argv) async {
  final p = ArgParser()
    ..addOption('dir', mandatory: true)
    ..addOption(
      'detector',
      defaultsTo: 'both',
      allowed: ['both', 'libmatch', 'scan'],
    )
    ..addOption(
      'cmd',
      help: 'full libmatch command line; {root} is replaced by the corpus root',
    )
    ..addOption('exe', help: 'compiled saropa_scan executable')
    ..addOption(
      'gate',
      help: 'e.g. recall=0.5,call=0.8,decoy-precision=0.95,critical=0,time=120',
    )
    ..addOption('json')
    ..addOption(
      'scan-args',
      help:
          'extra scan flags, e.g. --no-lib-match for the catalog-only baseline',
    )
    ..addOption(
      'label',
      help: 'name used for the detail file (detail_<label>.json)',
    )
    ..addFlag('quiet', abbr: 'q', negatable: false);
  final a = p.parse(argv);
  final dir = a['dir'] as String;
  final truth = jsonDecode(
    File('$dir/truth.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  final entries = [
    for (final e in truth['entries'] as List)
      Entry((e as Map).cast<String, dynamic>()),
  ];
  final root = '$dir/corpus';
  final sc = resolveScanner(a['exe'] as String?);
  final det = a['detector'] as String;
  final runs = <String, RunResult>{};
  if (det != 'scan') {
    final cmd = a['cmd'] != null
        ? splitCommand(a['cmd'] as String)
        : [...sc.prefix, 'libmatch', '--format', 'json'];
    runs['libmatch'] = await runDetector(cmd, root, workDir: sc.workDir);
  }
  if (det != 'libmatch') {
    runs['scan'] = await runDetector(
      [
        ...sc.prefix,
        'scan',
        '--format',
        'json',
        '--no-log',
        '--no-cache',
        '--all',
        ...splitCommand((a['scan-args'] as String?) ?? ''),
      ],
      root,
      workDir: sc.workDir,
    );
  }
  final report = <String, dynamic>{
    'dir': dir,
    'detectors': <String, dynamic>{},
  };
  String? primary;
  for (final k in runs.keys) {
    final r = runs[k]!;
    if (!r.ok) {
      stdout.writeln(
        '\n=== $k: NOT AVAILABLE ===\n${r.command.join(' ')}\n${r.error}',
      );
      (report['detectors'] as Map)[k] = {'available': false, 'error': r.error};
      continue;
    }
    primary ??= k;
    (report['detectors'] as Map)[k] = _evaluate(
      k,
      r,
      entries,
      dir,
      a['quiet'] as bool,
      label: a['label'] as String? ?? k,
    );
  }
  if (a['json'] != null) {
    File(a['json'] as String)
        .writeAsStringSync(const JsonEncoder.withIndent(' ').convert(report));
  }
  final gate = a['gate'] as String?;
  if (gate != null) {
    final first = runs.keys.first;
    final res = (report['detectors'] as Map)[first] as Map;
    if (res['available'] == false) {
      stdout.writeln('GATE: primary detector $first unavailable: FAIL');
      exit(2);
    }
    var failed = false;
    for (final kv in gate.split(',')) {
      final parts = kv.split('=');
      final key = parts[0].trim();
      // Gate threshold comes from the CLI (`key=0.9`); strict helper gives a
      // clear error for a missing/malformed value instead of RangeError/Format.
      final want = parseDoubleArg(
        'gate',
        parts.length > 1 ? parts[1] : null,
      );
      double got;
      bool ok;
      switch (key) {
        case 'recall':
        case 'call':
        case 'located':
          got = (res[key] as num).toDouble();
          ok = got >= want;
        case 'decoy-precision':
          got = (res['decoyPrecision'] as num).toDouble();
          ok = got >= want;
        case 'precision':
          got = (res['findingPrecision'] as num).toDouble();
          ok = got >= want;
        case 'diverge':
          got = (res['divergeFlagged'] as num).toDouble();
          ok = got >= want;
        case 'critical-definite':
          got = (res['criticalDefinite'] as num).toDouble();
          ok = got <= want;
        case 'critical':
          got = (res['critical'] as num).toDouble();
          ok = got <= want;
        case 'time':
          got = (res['seconds'] as num).toDouble();
          ok = got <= want;
        default:
          if (key.startsWith('recall.')) {
            final o = (res['byOperator'] as Map)[key.substring(7)] as Map?;
            got = o == null || (o['n'] as int) == 0
                ? 0
                : (o['memberCorrect'] as int) / (o['n'] as int);
            ok = got >= want;
          } else {
            stdout.writeln('GATE unknown key $key');
            exit(2);
          }
      }
      stdout.writeln(
        'GATE $first $key ${got.toStringAsFixed(2)} ${key.startsWith('critical') || key == 'time' ? '<=' : '>='} $want: ${ok ? 'ok' : 'FAIL'}',
      );
      failed |= !ok;
    }
    if (failed) exit(1);
  }
}
