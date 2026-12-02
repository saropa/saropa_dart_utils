import 'package:saropa_scan/src/verify/exec_sandbox.dart';
import 'package:saropa_scan/src/wow/precommit.dart';
import 'package:test/test.dart';

void main() {
  const Map<String, String> win = <String, String>{
    'SystemRoot': r'D:\Win',
    'ComSpec': r'D:\Win\System32\cmd.exe',
    'PATHEXT': '.COM;.EXE',
    'LOCALAPPDATA': r'C:\Users\a b\AppData\Local',
    'APPDATA': r'C:\Users\a b\AppData\Roaming',
    'SECRET_TOKEN': 'x',
  };

  test(
      'windows scrubbed env uses real SystemRoot, keeps pub cache vars, drops secrets',
      () {
    final Map<String, String> e = scrubbedEnvironment(
      r'C:\w',
      exe: r'C:\dart\dart.exe',
      env: win,
      windows: true,
    );
    expect(e['PATH'], r'C:\dart;D:\Win\System32;D:\Win');
    expect(e['SystemRoot'], r'D:\Win');
    expect(e['ComSpec'], r'D:\Win\System32\cmd.exe');
    expect(e['PATHEXT'], '.COM;.EXE');
    expect(e['PUB_CACHE'], r'C:\Users\a b\AppData\Local\Pub\Cache');
    expect(e['APPDATA'], r'C:\Users\a b\AppData\Roaming');
    expect(e.containsKey('SECRET_TOKEN'), isFalse);
    expect(e['PATH'], isNot(contains(r'C:\Windows')));
  });

  test('windows env var names are matched case-insensitively', () {
    final Map<String, String> e = scrubbedEnvironment(
      'w',
      env: <String, String>{'SYSTEMROOT': r'E:\W'},
      windows: true,
    );
    expect(e['SystemRoot'], r'E:\W');
  });

  test('pubCachePath precedence', () {
    expect(
      pubCachePath(
        env: <String, String>{'PUB_CACHE': 'X', 'LOCALAPPDATA': 'L'},
        windows: true,
      ),
      'X',
    );
    expect(
      pubCachePath(
        env: <String, String>{'LOCALAPPDATA': r'C:\L'},
        windows: true,
      ),
      r'C:\L\Pub\Cache',
    );
    expect(
      pubCachePath(env: <String, String>{'HOME': '/h'}, windows: false),
      '/h/.pub-cache',
    );
    expect(
      pubCachePath(env: <String, String>{'HOME': '/h'}, windows: true),
      isNull,
    );
    expect(pubCachePath(env: <String, String>{}, windows: false), isNull);
  });

  test('hook uses -z, quotes the command and stays POSIX sh', () {
    final String s = hookScript(command: r'C:\Program Files\Dart\bin\dart.exe');
    expect(s, startsWith('#!/bin/sh'));
    expect(s, contains('--name-only -z'));
    expect(s, contains(r'"$SAROPA_SCAN" "$@"'));
    expect(s, isNot(contains(r'$SAROPA_SCAN scan')));
    expect(s, isNot(contains('\r')));
  });
}
