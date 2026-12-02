/// Reads labelled worksheets (JSON or Markdown from `label.dart`) and prints precision by
/// similarity bucket, size bucket and safety tier, plus cumulative-threshold tables used to
/// choose the similarity / minimum-size cut-offs.
///
///   dart run bench/bin/calibrate.dart ws1.json [ws2.md ...] [--target 0.9] [--min-n 10] [--json out.json]
///
/// Precision definitions (plans/scanner/dupes/09_evaluation.md section 4):
///   raw         (accept + accept-edit + real-but-skip) / labelled
///   actionable  (accept + accept-edit) / labelled
///   strict      accept / labelled
/// Wilson 95% intervals are shown for actionable precision. When the same finding is labelled in
/// two worksheets (two reviewers) Cohen's kappa on the verdicts is printed (rubric needs >= 0.6).
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:args/args.dart';

import '../src/cli_args.dart';

const _verdicts = ['accept', 'accept-edit', 'real-but-skip', 'false'];

String? _norm(String v) {
  final t = v.trim().toLowerCase().replaceAll('_', '-').replaceAll(' ', '-');
  switch (t) {
    case 'accept':
    case 'a':
    case 'yes':
      return 'accept';
    case 'accept-edit':
    case 'ae':
    case 'edit':
      return 'accept-edit';
    case 'real-but-skip':
    case 'rbs':
    case 'skip':
      return 'real-but-skip';
    case 'false':
    case 'f':
    case 'no':
      return 'false';
  }
  return null;
}

class Row {
  Row(
    this.sig,
    this.verdict,
    this.sim,
    this.size,
    this.tier,
    this.reason,
    this.rule,
  );
  final String sig, tier, reason, rule;
  final String verdict;
  final double? sim;
  final int size;
}

List<Row> _readJson(String path) {
  final j = jsonDecode(File(path).readAsStringSync()) as Map<String, dynamic>;
  final out = <Row>[];
  for (final e in j['findings'] as List) {
    final m = (e as Map).cast<String, dynamic>();
    final v = _norm(m['verdict'] as String? ?? '');
    if (v == null) continue;
    out.add(
      Row(
        '${m['sig']}',
        v,
        (m['similarity'] as num?)?.toDouble(),
        (m['size'] as num?)?.toInt() ?? 0,
        '${m['tier']}',
        '${m['reason'] ?? ''}',
        '${m['ruleId']}',
      ),
    );
  }
  return out;
}

List<Row> _readMd(String path) {
  final text = File(path).readAsStringSync();
  final out = <Row>[];
  for (final block in text.split(RegExp(r'\n---\n')).skip(1)) {
    final meta = RegExp(r'<!--\s*(\{.*?\})\s*-->').firstMatch(block);
    final ver = RegExp(r'\*\*verdict:\*\*[ \t]*([^\n]*)').firstMatch(block);
    if (meta == null || ver == null) continue;
    final v = _norm(ver.group(1)!);
    if (v == null) continue;
    final m = jsonDecode(meta.group(1)!) as Map<String, dynamic>;
    final reason = RegExp(r'\*\*reason:\*\*[ \t]*([^\n]*)')
            .firstMatch(block)
            ?.group(1)
            ?.trim() ??
        '';
    out.add(
      Row(
        '${m['sig']}',
        v,
        (m['similarity'] as num?)?.toDouble(),
        (m['size'] as num?)?.toInt() ?? 0,
        '${m['tier']}',
        reason,
        '${m['rule']}',
      ),
    );
  }
  return out;
}

(double, double) wilson(int k, int n, [double z = 1.96]) {
  if (n == 0) return (0, 1);
  final p = k / n;
  final d = 1 + z * z / n;
  final c = (p + z * z / (2 * n)) / d;
  final h = z * sqrt(p * (1 - p) / n + z * z / (4 * n * n)) / d;
  return (max(0, c - h), min(1, c + h));
}

String _simBucket(double? s) {
  if (s == null) return 'na';
  if (s < 0.7) return '<0.70';
  if (s < 0.8) return '0.70-0.79';
  if (s < 0.9) return '0.80-0.89';
  if (s < 0.95) return '0.90-0.94';
  return '>=0.95';
}

String _sizeBucket(int n) {
  if (n <= 1) return '1';
  if (n <= 4) return '2-4';
  if (n <= 9) return '5-9';
  if (n <= 24) return '10-24';
  return '25+';
}

String _f(double x) => (100 * x).toStringAsFixed(0).padLeft(3);

Map<String, dynamic> _stats(List<Row> g) {
  final c = {
    for (final v in _verdicts) v: g.where((r) => r.verdict == v).length,
  };
  final n = g.length;
  final act = c['accept']! + c['accept-edit']!;
  final raw = act + c['real-but-skip']!;
  final (lo, hi) = wilson(act, n);
  return {
    'n': n,
    'accept': c['accept'],
    'acceptEdit': c['accept-edit'],
    'realButSkip': c['real-but-skip'],
    'false': c['false'],
    'raw': n == 0 ? 0.0 : raw / n,
    'actionable': n == 0 ? 0.0 : act / n,
    'strict': n == 0 ? 0.0 : c['accept']! / n,
    'ci95': [lo, hi],
  };
}

void _table(
  String title,
  List<Row> rows,
  String Function(Row) key,
  List<String> order,
  Map<String, dynamic> json,
) {
  print('\n$title');
  print(
    '${'bucket'.padRight(12)}${'n'.padLeft(4)}  acc  edit  skip  false   raw  actionable  strict   95% CI (actionable)',
  );
  final groups = <String, List<Row>>{};
  for (final r in rows) {
    groups.putIfAbsent(key(r), () => []).add(r);
  }
  final keys = [
    ...order.where(groups.containsKey),
    ...groups.keys.where((k) => !order.contains(k)),
  ];
  for (final k in keys) {
    final s = _stats(groups[k]!);
    final ci = s['ci95'] as List;
    print(
      '${k.padRight(12)}${'${s['n']}'.padLeft(4)}  ${'${s['accept']}'.padLeft(3)}  ${'${s['acceptEdit']}'.padLeft(4)}  ${'${s['realButSkip']}'.padLeft(4)}  ${'${s['false']}'.padLeft(5)}  ${_f(s['raw'] as double)}%  ${_f(s['actionable'] as double)}%      ${_f(s['strict'] as double)}%   [${_f(ci[0] as double)}%, ${_f(ci[1] as double)}%]',
    );
    (json[title] ??= <String, dynamic>{})[k] = s;
  }
}

void main(List<String> argv) {
  final p = ArgParser()
    ..addOption(
      'target',
      defaultsTo: '0.9',
      help: 'actionable precision to reach',
    )
    ..addOption(
      'min-n',
      defaultsTo: '10',
      help: 'minimum labelled findings behind a recommendation',
    )
    ..addOption('json');
  final a = p.parse(argv);
  if (a.rest.isEmpty) {
    stderr.writeln(
      'usage: calibrate.dart worksheet.(json|md) [...] [--target 0.9] [--min-n 10] [--json out.json]',
    );
    exit(2);
  }
  // Strict tryParse helpers: bad flag values throw a clear ArgumentError.
  final target = parseDoubleArg('target', a['target'] as String?);
  final minN = parseIntArg('min-n', a['min-n'] as String?);

  final sheets = <List<Row>>[];
  for (final path in a.rest) {
    sheets.add(path.endsWith('.md') ? _readMd(path) : _readJson(path));
    print('${path}: ${sheets.last.length} labelled');
  }
  // first label per signature is the working label; further ones are for kappa
  final bySig = <String, List<Row>>{};
  for (final s in sheets) {
    for (final r in s) {
      bySig.putIfAbsent(r.sig, () => []).add(r);
    }
  }
  final rows = [for (final l in bySig.values) l.first];
  if (rows.isEmpty) {
    print('no labelled findings yet (fill the `verdict` fields first)');
    exit(0);
  }
  final json = <String, dynamic>{};
  final all = _stats(rows);
  print(
    '\nLabelled ${rows.length} findings: raw ${_f(all['raw'] as double)}%, actionable ${_f(all['actionable'] as double)}%, '
    'strict ${_f(all['strict'] as double)}%  (actionable 95% CI ${_f((all['ci95'] as List)[0] as double)}-${_f((all['ci95'] as List)[1] as double)}%)',
  );
  json['overall'] = all;

  _table(
      'By similarity bucket',
      rows,
      (r) => _simBucket(r.sim),
      [
        '<0.70',
        '0.70-0.79',
        '0.80-0.89',
        '0.90-0.94',
        '>=0.95',
        'na',
      ],
      json);
  _table(
      'By size bucket (lines)',
      rows,
      (r) => _sizeBucket(r.size),
      [
        '1',
        '2-4',
        '5-9',
        '10-24',
        '25+',
      ],
      json);
  _table(
      'By safety tier',
      rows,
      (r) => r.tier,
      [
        'safe',
        'review',
        'unsafe',
        'none',
      ],
      json);

  // false-positive reasons
  final reasons = <String, int>{};
  for (final r in rows.where(
    (r) => r.verdict == 'real-but-skip' || r.verdict == 'false',
  )) {
    final k = r.reason.isEmpty ? '(none given)' : r.reason;
    reasons[k] = (reasons[k] ?? 0) + 1;
  }
  if (reasons.isNotEmpty) {
    print('\nReasons for real-but-skip / false:');
    for (final e in (reasons.entries.toList()
      ..sort((x, y) => y.value.compareTo(x.value)))) {
      print('  ${e.value.toString().padLeft(3)}  ${e.key}');
    }
    json['reasons'] = reasons;
  }
  final badRules = <String, List<Row>>{};
  for (final r in rows) {
    badRules.putIfAbsent(r.rule, () => []).add(r);
  }
  final worst = badRules.entries.where((e) => e.value.length >= 3).toList()
    ..sort(
      (x, y) => (_stats(x.value)['actionable'] as double).compareTo(
        _stats(y.value)['actionable'] as double,
      ),
    );
  if (worst.isNotEmpty) {
    print('\nLowest actionable precision by rule (n >= 3):');
    for (final e in worst.take(8)) {
      print(
        '  ${e.key.padRight(34)} n=${e.value.length.toString().padLeft(3)} actionable ${_f(_stats(e.value)['actionable'] as double)}%',
      );
    }
  }

  // cumulative thresholds
  final withSim = rows.where((r) => r.sim != null).toList();
  Map<String, dynamic>? recSim;
  if (withSim.isNotEmpty) {
    print(
      '\nCumulative by minimum similarity (findings at or above the threshold)',
    );
    print('threshold     n  kept  actionable  meets target $target');
    for (final t in [0.5, 0.6, 0.7, 0.75, 0.8, 0.85, 0.9, 0.95, 0.98]) {
      final g = withSim.where((r) => r.sim! >= t).toList();
      if (g.isEmpty) continue;
      final s = _stats(g);
      final ok = (s['actionable'] as double) >= target && g.length >= minN;
      print(
        '${t.toStringAsFixed(2).padLeft(9)}  ${g.length.toString().padLeft(4)}  ${_f(g.length / withSim.length)}%  ${_f(s['actionable'] as double)}%        ${ok ? 'yes' : 'no'}',
      );
      if (ok && recSim == null)
        recSim = {
          'similarity': t,
          'n': g.length,
          'actionable': s['actionable'],
        };
    }
  }
  print('\nCumulative by minimum size (lines)');
  print('minLines      n  kept  actionable  meets target $target');
  Map<String, dynamic>? recSize;
  for (final t in [1, 2, 3, 4, 5, 6, 8, 10, 15, 25]) {
    final g = rows.where((r) => r.size >= t).toList();
    if (g.isEmpty) continue;
    final s = _stats(g);
    final ok = (s['actionable'] as double) >= target && g.length >= minN;
    print(
      '${t.toString().padLeft(8)}  ${g.length.toString().padLeft(4)}  ${_f(g.length / rows.length)}%  ${_f(s['actionable'] as double)}%        ${ok ? 'yes' : 'no'}',
    );
    if (ok && recSize == null)
      recSize = {'minLines': t, 'n': g.length, 'actionable': s['actionable']};
  }
  print('\nRecommendation (target actionable precision $target, n >= $minN):');
  print(
    '  min similarity: ${recSim == null ? 'none of the tested thresholds reaches the target (label more or fix rules)' : recSim['similarity']}',
  );
  print(
    '  min size:       ${recSize == null ? 'none reaches the target' : '${recSize['minLines']} line(s)'}',
  );
  json['recommendation'] = {'similarity': recSim, 'size': recSize};

  // inter-reviewer agreement
  final pairs = [
    for (final l in bySig.values)
      if (l.length >= 2) (l[0].verdict, l[1].verdict),
  ];
  if (pairs.length >= 5) {
    final n = pairs.length;
    final agree = pairs.where((p) => p.$1 == p.$2).length / n;
    var pe = 0.0;
    for (final v in _verdicts) {
      pe += pairs.where((p) => p.$1 == v).length /
          n *
          pairs.where((p) => p.$2 == v).length /
          n;
    }
    final kappa = pe >= 1 ? 1.0 : (agree - pe) / (1 - pe);
    print(
      '\nInter-reviewer agreement on $n shared findings: ${_f(agree)}%, Cohen kappa ${kappa.toStringAsFixed(2)} '
      '${kappa >= 0.6 ? '(ok)' : '(below 0.6: rewrite the rubric)'}',
    );
    json['kappa'] = kappa;
  }
  if (a['json'] != null) {
    File(a['json'] as String)
        .writeAsStringSync(const JsonEncoder.withIndent(' ').convert(json));
  }
}
