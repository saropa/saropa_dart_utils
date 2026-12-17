// Tests for the `.saropa_scan` -> `.saropa/scan` state directory migration
// (migrateLegacyState in lib/src/state_dir.dart).
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:saropa_scan/src/state_dir.dart';
import 'package:test/test.dart';

void main() {
  late Directory root;

  setUp(() {
    root = Directory.systemTemp.createTempSync('saropa_state_mig_');
    // Each test uses a fresh root, but reset anyway so memoisation never hides a bug.
    resetStateMigrationForTests();
  });
  tearDown(() => root.deleteSync(recursive: true));

  String legacy([String rel = '']) => p.join(root.path, '.saropa_scan', rel);
  String fresh([String rel = '']) => p.join(root.path, '.saropa', 'scan', rel);

  test('fresh move: whole legacy dir is renamed, other .saropa data kept', () {
    // A sibling tool's data under `.saropa` must survive untouched.
    Directory(p.join(root.path, '.saropa', 'other'))
        .createSync(recursive: true);
    File(p.join(root.path, '.saropa', 'other', 'x.txt')).writeAsStringSync('x');
    Directory(legacy('cache')).createSync(recursive: true);
    File(legacy('run.log')).writeAsStringSync('log');
    File(legacy(p.join('cache', 'a.json'))).writeAsStringSync('{}');

    migrateLegacyState(root.path);

    expect(Directory(legacy()).existsSync(), isFalse);
    expect(File(fresh('run.log')).readAsStringSync(), 'log');
    expect(File(fresh(p.join('cache', 'a.json'))).existsSync(), isTrue);
    expect(
      File(p.join(root.path, '.saropa', 'other', 'x.txt')).readAsStringSync(),
      'x',
    );
  });

  test('creates .saropa when missing', () {
    Directory(legacy()).createSync();
    File(legacy('run.log')).writeAsStringSync('log');
    migrateLegacyState(root.path);
    expect(File(fresh('run.log')).existsSync(), isTrue);
  });

  test('both exist: moves only missing entries, conflicts stay put', () {
    Directory(legacy()).createSync();
    File(legacy('only_old.json')).writeAsStringSync('old');
    File(legacy('both.json')).writeAsStringSync('old-both');
    Directory(fresh()).createSync(recursive: true);
    File(fresh('both.json')).writeAsStringSync('new-both');

    migrateLegacyState(root.path);

    expect(File(fresh('only_old.json')).readAsStringSync(), 'old');
    // The new location wins; the legacy conflict is left alone.
    expect(File(fresh('both.json')).readAsStringSync(), 'new-both');
    expect(File(legacy('both.json')).readAsStringSync(), 'old-both');
    expect(File(legacy('only_old.json')).existsSync(), isFalse);
  });

  test('symlinked legacy dir is refused and never followed', () {
    final outside = Directory.systemTemp.createTempSync('saropa_mig_out_');
    addTearDown(() => outside.deleteSync(recursive: true));
    File(p.join(outside.path, 'secret.txt')).writeAsStringSync('s');
    Link(legacy()).createSync(outside.path);

    migrateLegacyState(root.path);

    expect(FileSystemEntity.isLinkSync(legacy()), isTrue);
    expect(Directory(fresh()).existsSync(), isFalse);
    expect(File(p.join(outside.path, 'secret.txt')).existsSync(), isTrue);
  });

  test('symlinked entry inside legacy dir is not moved in a merge', () {
    final outside = Directory.systemTemp.createTempSync('saropa_mig_out_');
    addTearDown(() => outside.deleteSync(recursive: true));
    Directory(legacy()).createSync();
    Link(legacy('lnk')).createSync(outside.path);
    Directory(fresh()).createSync(recursive: true);

    migrateLegacyState(root.path);

    expect(FileSystemEntity.isLinkSync(legacy('lnk')), isTrue);
    expect(FileSystemEntity.typeSync(fresh('lnk'), followLinks: false),
        FileSystemEntityType.notFound);
  });

  test('symlinked .saropa parent aborts the migration', () {
    final outside = Directory.systemTemp.createTempSync('saropa_mig_out_');
    addTearDown(() => outside.deleteSync(recursive: true));
    Link(p.join(root.path, '.saropa')).createSync(outside.path);
    Directory(legacy()).createSync();
    File(legacy('run.log')).writeAsStringSync('log');

    migrateLegacyState(root.path);

    expect(File(legacy('run.log')).existsSync(), isTrue);
    expect(Directory(p.join(outside.path, 'scan')).existsSync(), isFalse);
  });

  test('no legacy dir: no-op, nothing created', () {
    migrateLegacyState(root.path);
    expect(Directory(p.join(root.path, '.saropa')).existsSync(), isFalse);
    expect(Directory(legacy()).existsSync(), isFalse);
  });

  test('gateway read triggers the migration once per root', () {
    Directory(legacy()).createSync();
    File(legacy('last_run.json')).writeAsStringSync('{"a":1}');
    expect(readStateText(root.path, 'last_run.json'), '{"a":1}');
    expect(File(fresh('last_run.json')).existsSync(), isTrue);
    expect(Directory(legacy()).existsSync(), isFalse);
  });
}
