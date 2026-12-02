import 'dart:io';

import 'package:saropa_scan/src/wow/incremental_cache.dart';
import 'package:test/test.dart';

void main() {
  late Directory d;
  setUp(() => d = Directory.systemTemp.createTempSync('cache'));
  tearDown(() => d.deleteSync(recursive: true));

  List<Map<String, dynamic>> scan(String f, String c) => c.contains('BAD')
      ? <Map<String, dynamic>>[
          <String, dynamic>{'file': f, 'kind': 'replaceable'},
        ]
      : <Map<String, dynamic>>[];

  test('rescans only changed, reuses rest, prunes deleted, persists', () {
    final String p = '${d.path}/c.json';
    final IncrementalCache c = IncrementalCache(p, fingerprint: 'v1');
    int calls = 0;
    List<Map<String, dynamic>> run(
      IncrementalCache cc,
      Map<String, String> files,
    ) =>
        cc.scanIncremental(files, (String f, String t) {
          calls++;
          return scan(f, t);
        });
    expect(
      run(c, <String, String>{'a': 'ok', 'b': 'BAD', 'gone': 'x'}).length,
      1,
    );
    expect(calls, 3);
    c.save();

    final IncrementalCache c2 = IncrementalCache(p, fingerprint: 'v1')..load();
    calls = 0;
    int re = -1, reused = -1;
    final List<Map<String, dynamic>> r = c2.scanIncremental(
      <String, String>{'a': 'ok', 'b': 'BAD'},
      (String f, String t) {
        calls++;
        return scan(f, t);
      },
      stats: (int a, int b) {
        re = a;
        reused = b;
      },
    );
    expect(calls, 0);
    expect(r.length, 1);
    expect([re, reused], <int>[0, 2]);
    expect(c2.findingsFor('gone'), isNull);

    expect(c2.changed(<String, String>{'a': 'ok', 'b': 'fixed'}), <String>[
      'b',
    ]);
    run(c2, <String, String>{'a': 'ok', 'b': 'fixed'});
    expect(calls, 1);
    expect(c2.findingsFor('b'), isEmpty);
  });

  test('fingerprint mismatch or corrupt cache starts empty', () {
    final String p = '${d.path}/c.json';
    final IncrementalCache c = IncrementalCache(p, fingerprint: 'v1')
      ..store('a', 'x', <Map<String, dynamic>>[])
      ..save();
    expect(
      (IncrementalCache(p, fingerprint: 'v2')..load()).isFresh('a', 'x'),
      isFalse,
    );
    expect(
      (IncrementalCache(p, fingerprint: 'v1')..load()).isFresh('a', 'x'),
      isTrue,
    );
    File(p).writeAsStringSync('{{{');
    expect(
      (IncrementalCache(p, fingerprint: 'v1')..load()).isFresh('a', 'x'),
      isFalse,
    );
    expect(c.isFresh('a', 'y'), isFalse);
  });

  test('readDartFiles skips dot dirs and build', () {
    for (final String f in <String>[
      'lib/a.dart',
      '.dart_tool/b.dart',
      'build/c.dart',
      'lib/n.txt',
    ]) {
      File('${d.path}/$f')
        ..createSync(recursive: true)
        ..writeAsStringSync('x');
    }
    expect(readDartFiles(d.path).keys, <String>['lib/a.dart']);
  });

  test('watchLoop reports on change only', () async {
    File('${d.path}/a.dart').writeAsStringSync('ok');
    final IncrementalCache c = IncrementalCache('${d.path}/.c.json');
    final List<int> rescans = <int>[];
    final sub = watchLoop(
      d.path,
      c,
      scan,
      (List<Map<String, dynamic>> fs, int r) => rescans.add(r),
      interval: const Duration(milliseconds: 50),
    );
    await Future<void>.delayed(const Duration(milliseconds: 220));
    File('${d.path}/a.dart').writeAsStringSync('BAD');
    await Future<void>.delayed(const Duration(milliseconds: 220));
    await sub.cancel();
    expect(rescans, <int>[1, 1]);
  });
}
