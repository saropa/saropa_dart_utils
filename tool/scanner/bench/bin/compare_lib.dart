/// Compares engines on one library-duplication benchmark directory (reads the
/// `detail_<engine>.json` files written by `score_lib.dart --label <engine>`).
///
///   dart run bench/bin/compare_lib.dart --dir /tmp/lb1 --engines kgram,ulf,both,scan
///       [--index libindex.json] [--explain explain.txt] [--queue-ops exact,reformat,comments,rename]
///
/// Prints: headline per engine, recall by operator, recall by util area (library
/// category) per engine and for the union of the libmatch engines, and the work queue
/// of members that no engine found (with a reason).
library;

import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';

String _pct(num n, num d) =>
    d == 0 ? '  -  ' : '${(100 * n / d).toStringAsFixed(0).padLeft(3)}%';

void main(List<String> argv) {
  final p = ArgParser()
    ..addOption('dir', mandatory: true)
    ..addOption('engines', defaultsTo: 'kgram,ulf,both,scan')
    ..addOption('index', help: 'libindex.json (for never-found reasons)')
    ..addOption(
      'explain',
      help: 'saved stderr of `libmatch --explain` on the corpus',
    )
    ..addOption(
      'queue-ops',
      defaultsTo: 'exact,reformat,comments,rename,wrap_helper,combo,human',
    )
    ..addOption('queue-out');
  final a = p.parse(argv);
  final dir = a['dir'] as String;
  final engines = (a['engines'] as String).split(',');
  final det = <String, List<Map<String, dynamic>>>{};
  for (final e in engines) {
    final f = File('$dir/detail_$e.json');
    if (!f.existsSync()) continue;
    det[e] = [
      for (final x in (jsonDecode(f.readAsStringSync())['entries'] as List))
        (x as Map).cast<String, dynamic>(),
    ];
  }
  final names = det.keys.toList();
  if (names.isEmpty) {
    stderr.writeln('no detail files in $dir');
    exit(2);
  }
  final base = det[names.first]!;
  bool isMatch(Map<String, dynamic> e) =>
      e['expect'] == 'match' && e['decoy'] != true;
  final match = base.where(isMatch).toList();
  final ids = [for (final e in match) e['id'] as String];
  Map<String, Map<String, dynamic>> byId(String n) => {
    for (final e in det[n]!) e['id'] as String: e,
  };
  final idx = {for (final n in names) n: byId(n)};
  final libEngines = names.where((n) => n != 'scan').toList();

  bool found(String n, String id) => idx[n]![id]!['memberOk'] == true;
  bool foundAny(String id, List<String> ns) => ns.any((n) => found(n, id));

  final out = StringBuffer();
  out.writeln(
    '## Headline ($dir; ${match.length} match entries, '
    '${base.where((e) => e['expect'] == 'diverge').length} diverge, ${base.where((e) => e['decoy'] == true).length} decoys)',
  );
  out.writeln(
    'engine      recall(member)  located  call-correct  safe-crit(wrong safe)  decoy-FP  decoy-safe  secs',
  );
  for (final n in names) {
    final es = det[n]!;
    final m = es.where(isMatch).toList();
    final mem = m.where((e) => e['memberOk'] == true).length;
    final loc = m.where((e) => e['located'] == true).length;
    final call = m
        .where((e) => e['memberOk'] == true && e['callOk'] == true)
        .length;
    final crit = es.where((e) => e['critical'] == true).length;
    final critDef = es
        .where(
          (e) =>
              e['critical'] == true &&
              !'${e['criticalWhy']}'.contains('wrong member'),
        )
        .length;
    final dec = es.where((e) => e['decoy'] == true).toList();
    final fp = dec.where((e) => e['located'] == true).length;
    final fpSafe = dec.where((e) => e['critical'] == true).length;
    final secs =
        (jsonDecode(File('$dir/detail_$n.json').readAsStringSync())['seconds']
                as num)
            .toDouble();
    out.writeln(
      '${n.padRight(10)}  ${_pct(mem, m.length).padLeft(8)} ($mem)  ${_pct(loc, m.length).padLeft(5)}   '
                  '${_pct(call, mem).padLeft(6)} ($call/$mem)   $crit (definite-by-scorer $critDef)'
              .padRight(86) +
          '${fp.toString().padLeft(4)}      ${fpSafe.toString().padLeft(4)}    ${secs.toStringAsFixed(1)}',
    );
  }
  if (libEngines.length > 1) {
    final u = ids.where((id) => foundAny(id, libEngines)).length;
    out.writeln(
      'union of ${libEngines.join('+')}: ${_pct(u, ids.length)} ($u/${ids.length})',
    );
    for (final n in libEngines) {
      final only = ids
          .where(
            (id) =>
                found(n, id) &&
                !libEngines.where((o) => o != n).any((o) => found(o, id)),
          )
          .length;
      out.writeln('  found only by $n: $only');
    }
  }

  out.writeln('\n## Recall by operator (member-correct)');
  final ops = <String>[];
  for (final e in match) {
    if (!ops.contains(e['op'])) ops.add(e['op'] as String);
  }
  out.writeln(
    '${'operator'.padRight(16)} n   ${names.map((n) => n.padLeft(7)).join(' ')}',
  );
  for (final op in ops) {
    final g = match
        .where((e) => e['op'] == op)
        .map((e) => e['id'] as String)
        .toList();
    out.writeln(
      '${op.padRight(16)} ${g.length.toString().padLeft(3)} ${names.map((n) => _pct(g.where((id) => found(n, id)).length, g.length).padLeft(7)).join(' ')}',
    );
  }

  out.writeln('\n## Recall by util area (library category; match entries)');
  final cats = {for (final e in match) e['category'] as String}.toList()
    ..sort();
  out.writeln(
    '${'area'.padRight(14)} n   ${names.map((n) => n.padLeft(7)).join(' ')}   union(libmatch)',
  );
  for (final c in cats) {
    final g = match
        .where((e) => e['category'] == c)
        .map((e) => e['id'] as String)
        .toList();
    out.writeln(
      '${c.padRight(14)} ${g.length.toString().padLeft(3)} '
      '${names.map((n) => _pct(g.where((id) => found(n, id)).length, g.length).padLeft(7)).join(' ')}   '
      '${_pct(g.where((id) => foundAny(id, libEngines)).length, g.length).padLeft(7)}',
    );
  }

  // ---- triage of "critical" (safe finding that the scorer calls wrong) ----
  final idxMembers = <String, dynamic>{};
  final byRule = <String, List<dynamic>>{};
  if (a['index'] != null) {
    final d = jsonDecode(
      File(a['index'] as String).readAsStringSync(),
    ) as Map<String, dynamic>;
    for (final m in d['members'] as List) {
      final id = (m['id'] as String);
      idxMembers[id.contains('(') ? id.substring(0, id.indexOf('(')) : id] = m;
      (byRule['lib.${m['cat']}.${m['name']}'] ??= []).add(m);
    }
  }
  String sig(dynamic m) =>
      '${(m['tk'] as List).join(' ')}|${(m['hole'] as List?)?.join(',')}';
  if (idxMembers.isNotEmpty) {
    out.writeln(
      '\n## Triage of scorer-critical findings (safe finding judged wrong by the scorer)',
    );
    for (final n in names) {
      var twin = 0;
      final unexplained = <String>[];
      for (final e in det[n]!) {
        if (e['critical'] != true) continue;
        final why = '${e['criticalWhy']}';
        if (why.contains('wrong member')) {
          final want = idxMembers[e['member']];
          var allBenign = true;
          for (final h in (e['hitRules'] as List).cast<String>()) {
            if (!h.endsWith(':safe')) continue;
            final rule = h
                .substring(0, h.length - 5)
                .replaceAll('.diverges', '');
            final cands = byRule[rule] ?? const [];
            final ok = want != null && cands.any((m) => sig(m) == sig(want));
            if (!ok) allBenign = false;
          }
          if (allBenign) {
            twin++;
          } else {
            unexplained.add(
              '${e['id']} ${e['op']} expected ${(e['member'] as String).split('#').last} got ${e['hitRules']}',
            );
          }
        } else {
          unexplained.add(
            '${e['id']} ${e['op']} ${e['member']}: $why ${e['hitRules']}',
          );
        }
      }
      out.writeln(
        '$n: benign twin members (identical template): $twin; needs manual look: ${unexplained.length}',
      );
      for (final u in unexplained.take(8)) {
        out.writeln('    $u');
      }
      if (unexplained.length > 8)
        out.writeln('    ... +${unexplained.length - 8} more');
    }
  }

  // work queue
  final queueOps = (a['queue-ops'] as String).split(',').toSet();
  final byMember = <String, List<Map<String, dynamic>>>{};
  for (final e in match) {
    if (queueOps.contains(e['op']))
      (byMember[e['member'] as String] ??= []).add(e);
  }
  Map<String, dynamic> members = {};
  if (a['index'] != null) {
    final d = jsonDecode(
      File(a['index'] as String).readAsStringSync(),
    ) as Map<String, dynamic>;
    for (final m in d['members'] as List) {
      final id = (m['id'] as String);
      members[id.contains('(') ? id.substring(0, id.indexOf('(')) : id] = m;
    }
  }
  final rejectList = <(String, int, String, String)>[];
  if (a['explain'] != null && File(a['explain'] as String).existsSync()) {
    final re = RegExp(r'^rejected (\S+):(\d+) (\S+?): (.*)$');
    for (final l in File(a['explain'] as String).readAsLinesSync()) {
      final m = re.firstMatch(l);
      // `\d+` guarantees digits, but tryParse can still fail on overflow; skip
      // such an unusable line rather than throw (tryParse per lint rule).
      final line = m == null ? null : int.tryParse(m.group(2)!);
      if (m != null && line != null) {
        rejectList.add((m.group(1)!, line, m.group(3)!, m.group(4)!));
      }
    }
  }
  String reason(String memberId, List<Map<String, dynamic>> es) {
    final m = members[memberId];
    if (m != null) {
      if (m['match'] == false) return 'not matchable: ${m['skip']}';
      final tk = (m['tk'] as List?)?.length ?? 0;
      if (tk < 12) return 'too small ($tk tokens < minBodyTokens 12)';
      if (m['flutter'] == true)
        return 'flutter-only util (suppressed in pure-Dart project)';
      final body = (m['body'] as String?) ?? '';
      final priv = RegExp(r'(?<![\w.$])_[a-zA-Z]\w*')
          .allMatches(body)
          .map((x) => x.group(0))
          .toSet();
      if (priv.isNotEmpty)
        return 'body uses private/state symbols ${priv.take(3).join(',')} (not a pure copy; hole binding fails)';
    }
    final rs = <String>{};
    for (final e in es) {
      for (final r in rejectList) {
        if (r.$1 == e['file'] &&
            r.$2 >= (e['start'] as int) - 1 &&
            r.$2 <= (e['end'] as int)) {
          rs.add(
            r.$3.startsWith(memberId)
                ? r.$4
                : 'other member ${r.$3.split('#').last.split('(').first}: ${r.$4}',
          );
        }
      }
    }
    if (rs.isNotEmpty) return 'rejected: ${rs.take(2).join(' / ')}';
    final located = es.any(
      (e) => names.any((n) => idx[n]![e['id']]!['located'] == true),
    );
    if (located) return 'flagged as a different member / sub-idiom only';
    return 'no candidate retrieved (no anchor k-grams / ULF hash agreement)';
  }

  final never = <String>[];
  final lines = <String>[];
  for (final e in byMember.entries) {
    final es = e.value;
    if (es.any((x) => foundAny(x['id'] as String, names))) continue;
    never.add(e.key);
    lines.add(
      '${e.key} [${es.map((x) => x['op']).join(',')}]: ${reason(e.key, es)}',
    );
  }
  final everFound = byMember.keys.length - never.length;
  out.writeln(
    '\n## Work queue: members never found by any engine (ops: ${queueOps.join(',')})',
  );
  out.writeln(
    '${byMember.length} members with at least one such variant; found by some engine: $everFound; never found: ${never.length}',
  );
  final reasonCount = <String, int>{};
  for (final l in lines) {
    final r = l.substring(l.indexOf(': ') + 2);
    final k = r
        .replaceAll(RegExp(r'\(\d+ tokens.*\)'), '')
        .replaceAll(RegExp(r'symbols .*? \('), 'symbols (')
        .trim();
    final key = k.length > 70 ? k.substring(0, 70) : k;
    reasonCount[key] = (reasonCount[key] ?? 0) + 1;
  }
  final rc = reasonCount.entries.toList()
    ..sort((x, y) => y.value.compareTo(x.value));
  for (final r in rc.take(12)) {
    out.writeln('  ${r.value.toString().padLeft(4)}  ${r.key}');
  }
  if (a['queue-out'] != null)
    File(a['queue-out'] as String).writeAsStringSync(lines.join('\n'));
  stdout.write(out);
}
