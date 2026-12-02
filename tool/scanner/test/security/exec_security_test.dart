@Tags(['slow', 'exec'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:saropa_scan/src/verify/exec_sandbox.dart';
import 'package:saropa_scan/src/verify/harness.dart';
import 'package:saropa_scan/src/verify/samples.dart';
import 'package:saropa_scan/src/verify/verify_catalog.dart';
import 'package:saropa_scan/src/wow/equivalence.dart';
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('sec_exec_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  Future<SandboxResult> runDart(
    String src, {
    Duration? timeout,
    int cap = 1 << 20,
  }) {
    final File f = File(p.join(tmp.path, 's.dart'))..writeAsStringSync(src);
    return runSandboxed(
      Platform.resolvedExecutable,
      <String>[f.path],
      workingDirectory: tmp.path,
      timeout: timeout ?? const Duration(seconds: 30),
      maxOutputBytes: cap,
    );
  }

  group('opt-in execution', () {
    test('runEquivalence does not spawn unless allowExec', () async {
      final EquivalenceResult r = await runEquivalence(
        EquivalenceCase(id: 'a', original: 'x', replacement: 'x'),
      );
      expect(r.ran, isFalse);
      expect(r.error, contains('disabled'));
    });
  });

  group('hostile import strings (F7)', () {
    for (final String bad in <String>[
      "package:saropa_dart_utils/a.dart'; import 'dart:io'; //",
      "dart:io",
      "dart:ffi",
      "package:evil/x.dart",
      "package:saropa_dart_utils/../x.dart",
      "file:///etc/passwd",
      "package:saropa_dart_utils/a.dart\nimport 'dart:io';",
      r"package:saropa_dart_utils/${x}.dart",
    ]) {
      test('rejected: ${jsonEncode(bad)}', () {
        expect(isAllowedImportUri(bad), isFalse);
        expect(
          () => generateHarness(
            EquivalenceCase(
              id: 'a',
              original: 'x',
              replacement: 'x',
              imports: <String>[bad],
            ),
          ),
          throwsArgumentError,
        );
        final Synthesis s = Synthesis(
          params: <HoleSpec>[],
          original: '1',
          replacement: '1',
          statement: false,
          resultVariable: null,
        );
        expect(
          () => generateEntrySource(
            id: 'i',
            pattern: 'p',
            imports: <String>[bad],
            s: s,
          ),
          throwsArgumentError,
        );
      });
    }
    test('allowed imports pass', () {
      expect(
        isAllowedImportUri(
          'package:saropa_dart_utils/string/string_extensions.dart',
        ),
        isTrue,
      );
      expect(isAllowedImportUri('dart:math'), isTrue);
    });
    test('id/pattern cannot break out of the comment', () {
      final Synthesis s = Synthesis(
        params: <HoleSpec>[],
        original: '1',
        replacement: '1',
        statement: false,
        resultVariable: null,
      );
      final String src = generateEntrySource(
        id: "a\r\nimport 'dart:io';",
        pattern: "b import 'dart:io';\u0085import 'dart:io';",
        imports: <String>[],
        s: s,
      );
      expect(
        src
            .split(RegExp(r'[\r\n  \u0085]'))
            .where((String l) => l.startsWith('import \'dart:io')),
        isEmpty,
      );
      final String h = generateHarness(
        EquivalenceCase(
          id: "x\r\nimport 'dart:io';",
          original: 'x',
          replacement: 'x',
        ),
      );
      expect(
        h
            .split(RegExp(r'[\r\n  \u0085]'))
            .where((String l) => l.trimLeft().startsWith("import 'dart:io")),
        isEmpty,
      );
    });
    test('statement-breaking expressions rejected in equivalence', () {
      expect(
        () => generateHarness(
          EquivalenceCase(
            id: 'e',
            original: 'x; } void evil() {',
            replacement: 'x',
          ),
        ),
        throwsArgumentError,
      );
      expect(
        () => generateHarness(
          EquivalenceCase(id: 'e', original: 'x', replacement: 'x\n'),
        ),
        throwsArgumentError,
      );
    });
  });

  group('sandboxed runner (F1/F9)', () {
    test('runaway harness is killed and the process is gone', () async {
      final Stopwatch sw = Stopwatch()..start();
      final SandboxResult r = await runDart(
        'void main() { while (true) {} }',
        timeout: const Duration(seconds: 2),
      );
      expect(r.timedOut, isTrue);
      expect(sw.elapsed, lessThan(const Duration(seconds: 20)));
      // signal 0 style probe: sigcont to a dead pid returns false.
      await Future<void>.delayed(const Duration(milliseconds: 300));
      if (!Platform.isWindows)
        expect(Process.killPid(r.pid, ProcessSignal.sigcont), isFalse);
    });

    test('output flood is capped and the process killed', () async {
      final SandboxResult r = await runDart(
        "void main() { while (true) { print('x' * 10000); } }",
        cap: 100000,
      );
      expect(r.outputExceeded, isTrue);
      expect(r.stdout.length, lessThanOrEqualTo(100000));
    });

    test('environment secrets are not inherited', () async {
      final SandboxResult r = await runSandboxed(
        Platform.resolvedExecutable,
        <String>[
          (File(p.join(tmp.path, 'e.dart'))
                ..writeAsStringSync(
                  "import 'dart:io'; void main() { print(Platform.environment.keys.join(',')); }",
                ))
              .path,
        ],
        workingDirectory: tmp.path,
        extraEnv: const <String, String>{},
      );
      expect(r.stdout, isNot(contains('HOME,PATH,')));
      final Set<String> keys = r.stdout.trim().split(',').toSet();
      expect(keys, isNot(contains('SSH_AUTH_SOCK')));
      expect(keys, isNot(contains('GITHUB_TOKEN')));
      expect(
        Platform.environment.keys.where(
          (String k) =>
              keys.contains(k) &&
              !<String>{
                'PATH',
                'HOME',
                'TMPDIR',
                'TEMP',
                'TMP',
                'USERPROFILE',
                'SYSTEMROOT',
                'DART_DISABLE_TELEMETRY',
                'DART_SUPPRESS_ANALYTICS',
              }.contains(k),
        ),
        isEmpty,
      );
    });

    test('equivalence runs in a fresh temp dir with allowExec', () async {
      final EquivalenceResult r = await runEquivalence(
        EquivalenceCase(
          id: 'a',
          original: 'x == null || x.isEmpty',
          replacement: 'x?.isEmpty ?? true',
        ),
        allowExec: true,
      );
      expect(r.ran, isTrue, reason: r.error);
      expect(r.equivalent, isTrue);
    });

    test('equivalence times out and kills a spinning harness', () async {
      final EquivalenceResult r = await runEquivalence(
        EquivalenceCase(
          id: 'spin',
          original: 'x',
          replacement: '(() { while (true) {} })()',
        ),
        allowExec: true,
        timeout: const Duration(seconds: 3),
      );
      expect(r.ran, isFalse);
      expect(r.error, contains('killed'));
    });
  });

  group('forged result lines', () {
    const String nonce = 'aabbccddeeff00112233445566778899';
    final String good = jsonEncode(<String, dynamic>{
      '0': <String, dynamic>{
        'samples': 3,
        'diverged': 0,
        'divergences': <dynamic>[],
      },
    });
    test('valid line is accepted', () {
      expect(
        parseResultLine('noise\n$resultMarker$nonce:$good\n', nonce),
        isNotNull,
      );
    });
    test('line without / with wrong nonce is ignored', () {
      expect(parseResultLine('$resultMarker$good\n', nonce), isNull);
      expect(parseResultLine('$resultMarker:$good\n', nonce), isNull);
      expect(
        parseResultLine('$resultMarker${'0' * 32}:$good\n', nonce),
        isNull,
      );
    });
    test('duplicated line (forged before/after real) is rejected', () {
      expect(
        parseResultLine(
          '$resultMarker$nonce:$good\n$resultMarker$nonce:$good\n',
          nonce,
        ),
        isNull,
      );
    });
    test('schema violations rejected', () {
      for (final Object? bad in <Object?>[
        <String, dynamic>{
          '0': <String, dynamic>{
            'samples': 3,
            'diverged': 5,
            'divergences': <dynamic>[],
          },
        },
        <String, dynamic>{
          '0': <String, dynamic>{
            'samples': 'x',
            'diverged': 0,
            'divergences': <dynamic>[],
          },
        },
        <String, dynamic>{
          '0': <String, dynamic>{
            'samples': 3,
            'diverged': 1,
            'divergences': <dynamic>[],
          },
        },
        <String, dynamic>{
          'abc': <String, dynamic>{
            'samples': 1,
            'diverged': 0,
            'divergences': <dynamic>[],
          },
        },
        <dynamic>[1],
      ]) {
        expect(
          parseResultLine('$resultMarker$nonce:${jsonEncode(bad)}\n', nonce),
          isNull,
          reason: '$bad',
        );
      }
      expect(parseResultLine('$resultMarker$nonce:{not json\n', nonce), isNull);
    });
  });
}
