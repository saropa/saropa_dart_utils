// Subprocess used by lock_test.dart. Args: key=value pairs.
//   root, slots, lock=wait|fail|attach|off, timeoutMs, hold (ms), max, crash=1, lastrun=1, fp
import 'dart:convert';
import 'dart:io';

import 'package:saropa_scan/src/governor/governor.dart';

Future<void> main(List<String> args) async {
  final a = <String, String>{
    for (final s in args) s.split('=').first: s.substring(s.indexOf('=') + 1),
  };
  final opts = GovernorOptions(
    lock: LockPolicy.parse(a['lock'] ?? 'fail'),
    lockTimeout: Duration(milliseconds: int.parse(a['timeoutMs'] ?? '0')),
    maxConcurrentScans: int.parse(a['max'] ?? '1'),
    slotsDir: a['slots'],
    pollInterval: const Duration(milliseconds: 40),
    heartbeat: Duration(milliseconds: int.parse(a['hb'] ?? '3000')),
    changePriority: false,
  );
  final g = Governor(
    options: opts,
    sampler: FixedSampler(cores: 4),
    lister: FakeLister(const <ProcSample>[]),
  );
  final s = await g.session(a['root']!, err: stderr, fingerprint: a['fp']);
  final r = await s.acquire();
  stdout.writeln('RESULT ${r.status.name} ${r.exitCode} ${r.notes.join('|')}');
  if (r.mayScan) {
    stdout.writeln('HOLDING');
    await stdout.flush();
    if (a['crash'] == '1') exit(0); // leave the lock behind: stale pid
    await Future<void>.delayed(
      Duration(milliseconds: int.parse(a['hold'] ?? '500')),
    );
    if (a['lastrun'] == '1') {
      File('${a['root']}/.saropa_scan/last_run.json')
          .writeAsStringSync(jsonEncode(<String, dynamic>{'ok': true}));
    }
    s.release();
    stdout.writeln('RELEASED');
  }
  exit(r.exitCode);
}
