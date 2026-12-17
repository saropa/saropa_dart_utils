// Drives the real command entry points (runCli) with `excludeWorktrees` on
// and off against a temp repo holding a fake linked worktree.
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:saropa_scan/saropa_scan.dart';
import 'package:test/test.dart';

/// A small function body repeated verbatim so dupes/explain-cluster see a clone.
String _fn(String name) => 'int $name(List<int> xs) {\n'
    '  var t = 0;\n'
    '  for (final x in xs) { t += x; }\n'
    '  if (xs.isEmpty) { t -= 1; }\n'
    '  xs.sort((a, b) => b.compareTo(a));\n'
    '  t += xs.length.abs();\n'
    '  while (t > 1000) { t ~/= 2; }\n'
    '  xs.removeWhere((x) => x.isNegative);\n'
    '  return t;\n}\n';

/// Runs the CLI in-process and returns (exit code, stdout, stderr).
Future<(int, String, String)> cli(List<String> args) async {
  final o = StringBuffer(), e = StringBuffer();
  final code = await runCli(args, out: o, err: e);
  return (code, o.toString(), e.toString());
}

void main() {
  late Directory root;

  /// Writes the config file; [on] null means "no excludeWorktrees key".
  void config(bool? on) {
    final b = StringBuffer('lowPriorityMode: normal\n');
    if (on != null) b.writeln('excludeWorktrees: $on');
    File(p.join(root.path, 'saropa_scan.yaml')).writeAsStringSync('$b');
  }

  /// `summary.filesScanned` of a scan-style JSON report.
  int scanned(String out) =>
      ((jsonDecode(out) as Map)['summary'] as Map)['filesScanned'] as int;

  setUp(() {
    root = Directory.systemTemp.createTempSync('wtcmd');
    File(p.join(root.path, 'pubspec.yaml')).writeAsStringSync('name: demo\n');
    for (final f in <String>['lib/a.dart', 'lib/c.dart', 'wt/lib/b.dart']) {
      File(p.join(root.path, f))
        ..createSync(recursive: true)
        ..writeAsStringSync(_fn('f${f.length}'));
    }
    // Fake linked worktree: `.git` FILE pointing into .git/worktrees/.
    File(p.join(root.path, 'wt', '.git'))
        .writeAsStringSync('gitdir: /x/.git/worktrees/wt\n');
  });
  tearDown(() => root.deleteSync(recursive: true));

  const dupes = <String>['--min-statements', '3', '--min-occurrences', '2'];

  test('dupes honors excludeWorktrees from config', () async {
    config(true);
    final on = await cli(
        ['dupes', root.path, '--no-log', ...dupes, '--format', 'json']);
    config(false);
    final off = await cli(
        ['dupes', root.path, '--no-log', ...dupes, '--format', 'json']);
    expect(on.$2, isNot(contains('wt/lib/b.dart')));
    expect(off.$2, contains('wt/lib/b.dart'));
  });

  test('libmatch honors excludeWorktrees from config', () async {
    config(true);
    final on = await cli(['libmatch', root.path, '--format', 'json']);
    config(false);
    final off = await cli(['libmatch', root.path, '--format', 'json']);
    expect(scanned(on.$2), 2);
    expect(scanned(off.$2), 3);
  });

  test('doctor counts fewer files and does not flag the key', () async {
    Map<String, dynamic> check(String out, String id) =>
        ((jsonDecode(out) as Map)['checks'] as List)
            .cast<Map<String, dynamic>>()
            .firstWhere((c) => c['id'] == id);
    config(true);
    final on = await cli(['doctor', root.path, '--json']);
    config(false);
    final off = await cli(['doctor', root.path, '--json']);
    expect((check(on.$2, 'excludes')['data'] as Map)['scanned'], 2);
    expect((check(off.$2, 'excludes')['data'] as Map)['scanned'], 3);
    // The key is valid config; doctor must not report it as unknown.
    expect(on.$2, isNot(contains('unknown keys ignored')));
    // ...and must list it as a normal row whose source is the config file.
    final rows = (check(on.$2, 'config')['data'] as Map)['values'] as List;
    final row =
        rows.cast<Map>().firstWhere((r) => r['key'] == 'excludeWorktrees');
    expect(row['value'], true);
    expect(row['source'], startsWith('saropa_scan.yaml'));
  });

  test('explain-cluster honors excludeWorktrees from config', () async {
    /// Runs explain-cluster; asserts success so a "cluster not found" result
    /// (exit 2, empty stdout) can never satisfy the exclusion check silently.
    Future<String> run() async {
      final r = await cli([
        'explain-cluster',
        'clone-001',
        ...dupes,
        '--root',
        root.path,
        '--json',
      ]);
      expect(r.$1, 0, reason: r.$3);
      // Windows separators would otherwise hide a `wt/...` match.
      return r.$2.replaceAll(r'\\', '/');
    }

    config(true);
    final on = await run();
    config(false);
    final off = await run();
    expect(on, contains('lib/a.dart'));
    expect(on, isNot(contains('wt/lib/b.dart')));
    expect(off, contains('wt/lib/b.dart'));
  });

  test('explain-cluster --root keeps CLI --exclude globs', () async {
    config(false);
    final r = await cli([
      'explain-cluster',
      'clone-001',
      ...dupes,
      '--root',
      root.path,
      '--json',
      '--exclude',
      'lib/c.dart',
    ]);
    expect(r.$1, 0, reason: r.$3);
    expect(r.$2.replaceAll(r'\\', '/'), isNot(contains('lib/c.dart')));
  });

  test('explain-cluster --root: CLI --exclude also present in launch config',
      () async {
    // The launch directory (cwd) config already lists the same glob the CLI
    // passes; a set-difference recovery would drop it. Run from a cwd whose
    // saropa_scan.yaml contains `lib/c.dart` in its exclude list.
    final launch = Directory.systemTemp.createTempSync('wtlaunch');
    File(p.join(launch.path, 'pubspec.yaml')).writeAsStringSync('name: l\n');
    File(p.join(launch.path, 'saropa_scan.yaml'))
        .writeAsStringSync('exclude:\n  - lib/c.dart\n');
    final prev = Directory.current;
    Directory.current = launch;
    try {
      config(false);
      final r = await cli([
        'explain-cluster',
        'clone-001',
        ...dupes,
        '--root',
        root.path,
        '--json',
        '--exclude',
        'lib/c.dart',
      ]);
      expect(r.$1, 0, reason: r.$3);
      expect(r.$2.replaceAll(r'\\', '/'), isNot(contains('lib/c.dart')));
    } finally {
      // Restore the cwd BEFORE deleting `launch`: Windows cannot delete the
      // process's current directory.
      Directory.current = prev;
      launch.deleteSync(recursive: true);
    }
  });

  test('explain-cluster --root a subdirectory uses the project config',
      () async {
    // Worktree nested under lib/; the project config (at the repo root, not in
    // the --root directory) turns the option on.
    File(p.join(root.path, 'lib', 'wt2', '.git'))
      ..createSync(recursive: true)
      ..writeAsStringSync('gitdir: /x/.git/worktrees/wt2\n');
    File(p.join(root.path, 'lib', 'wt2', 'b.dart'))
        .writeAsStringSync(_fn('fb'));
    Future<String> run() async {
      final r = await cli([
        'explain-cluster',
        'clone-001',
        ...dupes,
        '--root',
        p.join(root.path, 'lib'),
        '--json',
      ]);
      expect(r.$1, 0, reason: r.$3);
      return r.$2.replaceAll(r'\\', '/');
    }

    config(true);
    final on = await run();
    config(false);
    final off = await run();
    expect(on, contains('lib/a.dart'));
    expect(on, isNot(contains('wt2/b.dart')));
    expect(off, contains('wt2/b.dart'));
  });

  test('explain-cluster --root via a symlinked path behaves the same',
      () async {
    final link = '${root.path}_link';
    try {
      Link(link).createSync(root.path);
    } on FileSystemException {
      // Symlink creation needs privileges on Windows; nothing to assert then.
      return;
    }
    try {
      config(true);
      final r = await cli([
        'explain-cluster',
        'clone-001',
        ...dupes,
        '--root',
        link,
        '--json',
      ]);
      expect(r.$1, 0, reason: r.$3);
      expect(r.$2.replaceAll(r'\\', '/'), isNot(contains('wt/lib/b.dart')));
    } finally {
      Link(link).deleteSync();
    }
  });

  group('scan', () {
    test('--exclude-worktrees flag excludes with config unset', () async {
      config(null);
      final off =
          await cli(['scan', root.path, '--no-log', '--format', 'json']);
      final on = await cli(
        [
          'scan',
          root.path,
          '--no-log',
          '--exclude-worktrees',
          '--format',
          'json'
        ],
      );
      expect(scanned(off.$2), 3);
      expect(scanned(on.$2), 2);
    });

    test('config true without the flag still excludes', () async {
      config(true);
      final r = await cli(['scan', root.path, '--no-log', '--format', 'json']);
      expect(scanned(r.$2), 2);
    });

    test('config false without the flag keeps worktree files', () async {
      config(false);
      final r = await cli(['scan', root.path, '--no-log', '--format', 'json']);
      expect(scanned(r.$2), 3);
    });
  });
}
