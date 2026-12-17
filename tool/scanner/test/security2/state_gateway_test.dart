import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:saropa_scan/saropa_scan.dart';
import 'package:saropa_scan/src/cache.dart';
import 'package:saropa_scan/src/models.dart';
import 'package:saropa_scan/src/report/report.dart';
import 'package:saropa_scan/src/state_dir.dart';
import 'package:test/test.dart';

void main() {
  late Directory d;
  setUp(() => d = Directory.systemTemp.createTempSync('s2state_'));
  tearDown(() => d.deleteSync(recursive: true));

  Directory project() {
    final root = Directory(p.join(d.path, 'proj'))..createSync();
    File(p.join(root.path, 'pubspec.yaml')).writeAsStringSync('name: x\n');
    return root;
  }

  test('S2-3 symlinked .saropa/scan is refused for reads and writes', () {
    final root = project();
    final outside = Directory(p.join(d.path, 'outside'))..createSync();
    Link(p.join(root.path, '.saropa', 'scan'))
        .createSync(outside.path, recursive: true);
    expect(writeStateText(root.path, 'last_run.json', '{}'), isFalse);
    expect(appendStateText(root.path, 'run.log', 'x'), isFalse);
    expect(ensureStateDir(root.path, 'cache'), isNull);
    ProjectLog(root.path).record(
      command: 'scan',
      findings: <Finding>[],
      filesScanned: 0,
      exitCode: 0,
      elapsed: Duration.zero,
    );
    expect(outside.listSync(), isEmpty);
    File(p.join(outside.path, 'secret.json')).writeAsStringSync('{}');
    expect(readStateText(root.path, 'secret.json'), isNull);
  });

  test('S2-3 symlinked file inside .saropa/scan is not written through', () {
    final root = project();
    Directory(p.join(root.path, '.saropa', 'scan')).createSync(recursive: true);
    final victim = File(p.join(d.path, 'victim.txt'))
      ..writeAsStringSync('PRECIOUS');
    Link(p.join(root.path, '.saropa', 'scan', 'last_run.json'))
        .createSync(victim.path);
    expect(writeStateText(root.path, 'last_run.json', 'overwritten'), isFalse);
    expect(victim.readAsStringSync(), 'PRECIOUS');
  });

  test(
    'state writes use temp files with random suffixes and leave none behind',
    () {
      final root = project();
      expect(writeStateText(root.path, 'a/b.json', '1'), isTrue);
      expect(writeStateText(root.path, 'a/b.json', '2'), isTrue);
      expect(readStateText(root.path, 'a/b.json'), '2');
      expect(
        Directory(p.join(root.path, '.saropa', 'scan', 'a'))
            .listSync()
            .map((e) => p.basename(e.path)),
        <String>['b.json'],
      );
    },
  );

  test('S2-4 a committed hostile cache injects nothing (no valid seal)', () {
    final root = project();
    const catKey = 'c', cfgKey = 'f';
    // Open once to learn the cache file name, then forge it.
    final good = ScanCache.open(
      root.path,
      catalogKey: catKey,
      configKey: cfgKey,
    );
    final forgedFinding = <String, dynamic>{'ruleId': 'evil'};
    good.store('lib/a.dart', 'deadbeef', <Map<String, dynamic>>[forgedFinding]);
    good.save(root.path);
    final cacheFile = Directory(p.join(root.path, '.saropa', 'scan', 'cache'))
        .listSync()
        .whereType<File>()
        .single;
    // Legit round trip with the user's secret works...
    expect(
      ScanCache.open(
        root.path,
        catalogKey: catKey,
        configKey: cfgKey,
      ).hashOf('lib/a.dart'),
      isNull,
      reason: 'save drops entries whose source file does not exist',
    );
    File(p.join(root.path, 'lib')).parent.createSync();
    Directory(p.join(root.path, 'lib')).createSync();
    File(p.join(root.path, 'lib', 'a.dart')).writeAsStringSync('x');
    good.store('lib/a.dart', 'deadbeef', <Map<String, dynamic>>[forgedFinding]);
    good.save(root.path);
    expect(
      ScanCache.open(
        root.path,
        catalogKey: catKey,
        configKey: cfgKey,
      ).hashOf('lib/a.dart'),
      'deadbeef',
    );
    // ...but tampering with the body, or an attacker-computed plain hash without the seal, is ignored.
    final doc =
        jsonDecode(cacheFile.readAsStringSync()) as Map<String, dynamic>;
    final e = ((doc['files'] as Map)['lib/a.dart']) as Map<String, dynamic>;
    e['f'] = <dynamic>[
      <String, dynamic>{'ruleId': 'tampered'},
    ];
    cacheFile.writeAsStringSync(jsonEncode(doc));
    expect(
      ScanCache.open(root.path, catalogKey: catKey, configKey: cfgKey).length,
      0,
      reason: 'body hash mismatch',
    );
    e['b'] = sha256Hex(
      jsonEncode(e['f']),
    ); // attacker recomputes the content hash...
    cacheFile.writeAsStringSync(jsonEncode(doc));
    expect(
      ScanCache.open(root.path, catalogKey: catKey, configKey: cfgKey).length,
      0,
      reason: 'seal needs the per-user secret',
    );
    e.remove('s');
    cacheFile.writeAsStringSync(jsonEncode(doc));
    expect(
      ScanCache.open(root.path, catalogKey: catKey, configKey: cfgKey).length,
      0,
    );
  });

  test(
    'S2-5 upstream consent in the repository saropa_scan.yaml is ignored',
    () async {
      final root = project();
      File(p.join(root.path, 'saropa_scan.yaml'))
          .writeAsStringSync('upstream:\n  enabled: true\n');
      final err = StringBuffer();
      final code = await runCli(
        <String>['upstream', '--root', root.path],
        out: StringBuffer(),
        err: err,
      );
      expect(code, 2);
      expect(err.toString(), contains('opt-in'));
    },
  );
}
