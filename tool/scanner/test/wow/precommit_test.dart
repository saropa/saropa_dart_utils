import 'dart:io';

import 'package:saropa_scan/src/wow/precommit.dart';
import 'package:test/test.dart';

void main() {
  test('parseStagedDart filters and handles NUL separation', () {
    expect(
      parseStagedDart('lib/a.dart\u0000README.md\u0000lib/b c.dart\u0000'),
      <String>['lib/a.dart', 'lib/b c.dart'],
    );
    expect(parseStagedDart(''), isEmpty);
  });

  test('stagedDartFiles uses injected git runner with cached diff', () async {
    List<String>? seen;
    final List<String> r = await stagedDartFiles(
      '/x',
      runGit: (List<String> a, String cwd) async {
        seen = a;
        return 'a.dart\u0000b.txt\u0000';
      },
    );
    expect(r, <String>['a.dart']);
    expect(seen, contains('--cached'));
  });

  test('install / update / foreign hook protection / uninstall', () {
    final Directory d = Directory.systemTemp.createTempSync('hook');
    addTearDown(() => d.deleteSync(recursive: true));
    expect(installHook(d.path), HookResult.noGitDir);
    Directory('${d.path}/.git').createSync();
    expect(installHook(d.path), HookResult.installed);
    final File h = File('${d.path}/.git/hooks/pre-commit');
    expect(h.readAsStringSync(), contains(hookMarker));
    if (!Platform.isWindows) expect(h.statSync().mode & 0x40, isNonZero);
    expect(installHook(d.path), HookResult.updated);
    h.writeAsStringSync('#!/bin/sh\necho mine\n');
    expect(installHook(d.path), HookResult.alreadyForeign);
    expect(h.readAsStringSync(), contains('mine'));
    expect(uninstallHook(d.path), HookResult.notInstalled);
    expect(installHook(d.path, force: true), HookResult.installed);
    expect(uninstallHook(d.path), HookResult.uninstalled);
    expect(h.existsSync(), isFalse);
  });

  test('hook script is syntactically valid sh', () {
    if (Platform.isWindows) return;
    final Directory d = Directory.systemTemp.createTempSync('hooksh');
    addTearDown(() => d.deleteSync(recursive: true));
    final File f = File('${d.path}/h.sh')..writeAsStringSync(hookScript());
    expect(Process.runSync('sh', <String>['-n', f.path]).exitCode, 0);
  });
}
