/// Regression tests: watching SIGTERM on Windows fails with errno 50, which
/// used to make every `scan`, `dupes` and `fix` run exit 2.
library;

import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:saropa_scan/src/cli.dart';
import 'package:saropa_scan/src/signals.dart';
import 'package:test/test.dart';

void main() {
  test('SIGTERM is not watched on Windows, and is kept elsewhere', () {
    expect(stopSignals(isWindows: true), [ProcessSignal.sigint]);
    expect(stopSignals(isWindows: false), [
      ProcessSignal.sigint,
      ProcessSignal.sigterm,
    ]);
  });

  test('a stop signal reports its name', () async {
    final reasons = <String>[];
    final subs = watchStopSignals(
      reasons.add,
      isWindows: false,
      watch: Stream<ProcessSignal>.value,
    );
    await Future<void>.delayed(Duration.zero);
    expect(reasons, ['SIGINT', 'SIGTERM']);
    for (final s in subs) {
      await s.cancel();
    }
  });

  // The real failure is an error event on the stream, not a throw from watch();
  // an unhandled one would fail this test.
  test('registration failures are swallowed, async or sync', () async {
    watchStopSignals(
      (_) => fail('nothing was signalled'),
      watch: (s) => Stream<ProcessSignal>.error(const SignalException('no')),
    );
    expect(
      watchStopSignals((_) {}, watch: (s) => throw const SignalException('no')),
      isEmpty,
    );
    await Future<void>.delayed(Duration.zero);
  });

  // No cancel token is passed, so the real signal wiring of this host runs.
  for (final cmd in <String>['scan', 'dupes', 'fix']) {
    test('$cmd runs with real signal wiring on this host', () async {
      final proj = Directory.systemTemp.createTempSync('saropa_sig_');
      addTearDown(() => proj.deleteSync(recursive: true));
      File(p.join(proj.path, 'pubspec.yaml')).writeAsStringSync('name: demo\n');
      Directory(p.join(proj.path, 'lib')).createSync();
      File(p.join(proj.path, 'lib', 'a.dart'))
          .writeAsStringSync('void main() {}\n');
      final err = StringBuffer();
      final code = await runCli(
        <String>[cmd, proj.path, if (cmd == 'fix') '--dry-run'],
        out: StringBuffer(),
        err: err,
      );
      // Give a late asynchronous registration error time to surface.
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(code, isNot(2), reason: '$err');
      expect('$err', isNot(contains('SignalException')));
    });
  }
}
