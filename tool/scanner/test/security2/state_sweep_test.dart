// Tests for the stale `<dest>.migrating-*` sweep (state_sweep.dart) and the
// one-time migration notice (takeMigrationNotice + the CLI stderr line).
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:saropa_scan/saropa_scan.dart';
import 'package:saropa_scan/src/state_dir.dart';
import 'package:test/test.dart';

void main() {
  late Directory root;

  setUp(() {
    root = Directory.systemTemp.createTempSync('saropa_state_sweep_');
    resetStateMigrationForTests();
  });
  tearDown(() => root.deleteSync(recursive: true));

  String saropa([String rel = '']) => p.join(root.path, '.saropa', rel);
  // A moment two hours ahead makes any just-created temp dir "stale".
  DateTime later() => DateTime.now().add(const Duration(hours: 2));

  group('sweepStaleMigrationTemps', () {
    test('removes a stale temp dir, with its contents', () {
      File(saropa('scan.migrating-123/a.json'))
        ..createSync(recursive: true)
        ..writeAsStringSync('partial');
      sweepStaleMigrationTemps(<String>[saropa()], now: later());
      expect(Directory(saropa('scan.migrating-123')).existsSync(), isFalse);
    });

    test('keeps a fresh temp dir (a live migration may own it)', () {
      Directory(saropa('scan.migrating-123')).createSync(recursive: true);
      sweepStaleMigrationTemps(<String>[saropa()]);
      expect(Directory(saropa('scan.migrating-123')).existsSync(), isTrue);
    });

    test('keeps look-alike names and real state, even when old', () {
      Directory(saropa('scan')).createSync(recursive: true);
      Directory(saropa('other.migrating-x')).createSync(); // not digits
      Directory(saropa('keep.migrating-9.bak')).createSync();
      sweepStaleMigrationTemps(<String>[saropa()], now: later());
      expect(Directory(saropa('scan')).existsSync(), isTrue);
      expect(Directory(saropa('other.migrating-x')).existsSync(), isTrue);
      expect(Directory(saropa('keep.migrating-9.bak')).existsSync(), isTrue);
    });

    test('does not follow or delete a symlink named like a temp', () {
      final Directory target = Directory(p.join(root.path, 'victim'))
        ..createSync();
      File(p.join(target.path, 'keep.txt')).writeAsStringSync('keep');
      Directory(saropa()).createSync();
      try {
        Link(saropa('scan.migrating-5')).createSync(target.path);
      } on FileSystemException {
        return; // no symlink privilege on this host: nothing to assert
      }
      sweepStaleMigrationTemps(<String>[saropa()], now: later());
      expect(File(p.join(target.path, 'keep.txt')).existsSync(), isTrue);
      expect(Link(saropa('scan.migrating-5')).existsSync(), isTrue);
    });

    test('a missing dir does not throw', () {
      expect(
        () => sweepStaleMigrationTemps(<String>[saropa('nope')], now: later()),
        returnsNormally,
      );
    });

    test('migrateLegacyState sweeps once per root, ahead of the move', () {
      Directory(saropa('scan.migrating-77')).createSync(recursive: true);
      // Real clock, default 1 h threshold: a fresh temp must survive.
      migrateLegacyState(root.path);
      expect(Directory(saropa('scan.migrating-77')).existsSync(), isTrue);
    });
  });

  group('migration notice', () {
    test('returned and armed only when something moved, once', () {
      Directory(p.join(root.path, '.saropa_scan')).createSync();
      File(p.join(root.path, '.saropa_scan', 'run.log')).writeAsStringSync('x');
      expect(migrateLegacyState(root.path), isTrue);
      expect(takeMigrationNotice(), migrationNoticeText);
      expect(takeMigrationNotice(), isNull); // consumed
      expect(migrateLegacyState(root.path), isFalse); // memoised repeat
    });

    test('nothing to migrate: no notice', () {
      expect(migrateLegacyState(root.path), isFalse);
      expect(takeMigrationNotice(), isNull);
    });

    test('conflict-only merge moves nothing: no notice', () {
      Directory(p.join(root.path, '.saropa_scan')).createSync();
      File(p.join(root.path, '.saropa_scan', 'a')).writeAsStringSync('o');
      Directory(saropa('scan')).createSync(recursive: true);
      File(saropa('scan/a')).writeAsStringSync('n');
      expect(migrateLegacyState(root.path), isFalse);
      expect(takeMigrationNotice(), isNull);
    });
  });

  group('CLI notice', () {
    late Directory proj;
    setUp(() {
      proj = Directory.systemTemp.createTempSync('saropa_notice_proj_');
      File(p.join(proj.path, 'pubspec.yaml')).writeAsStringSync('name: d\n');
      Directory(p.join(proj.path, 'lib')).createSync();
      Directory(p.join(proj.path, '.saropa_scan')).createSync();
      File(p.join(proj.path, '.saropa_scan', 'run.log')).writeAsStringSync('x');
    });
    tearDown(() => proj.deleteSync(recursive: true));

    Future<(String, String)> run(List<String> args) async {
      final StringBuffer o = StringBuffer();
      final StringBuffer e = StringBuffer();
      await runCli(<String>['scan', proj.path, ...args], out: o, err: e);
      return (o.toString(), e.toString());
    }

    test('stderr once, stdout JSON clean, silent on repeat', () async {
      final (String out, String err) = await run(<String>['--format', 'json']);
      expect(err, contains(migrationNoticeText));
      expect(() => jsonDecode(out), returnsNormally);
      expect(out, isNot(contains('Moved scanner state')));
      resetStateMigrationForTests();
      final (String _, String err2) = await run(<String>['--format', 'json']);
      expect(err2, isNot(contains(migrationNoticeText)));
    });

    test('--no-log prints no notice', () async {
      final (String _, String err) = await run(<String>['--no-log']);
      expect(err, isNot(contains(migrationNoticeText)));
    });
  });
}
