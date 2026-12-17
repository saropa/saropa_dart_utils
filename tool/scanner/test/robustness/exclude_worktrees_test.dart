// Tests for the opt-in `excludeWorktrees` walker option and config key.
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:saropa_scan/src/config.dart';
import 'package:saropa_scan/src/discovery.dart';
import 'package:test/test.dart';

void main() {
  late Directory tmp;

  /// Writes [rel] under the temp root with trivial content.
  void write(String rel, String text) {
    final f = File(p.join(tmp.path, rel))..createSync(recursive: true);
    f.writeAsStringSync(text);
  }

  List<String> walk({bool exclude = false}) => walkDartFiles(
        root: tmp.path,
        starts: <String>[tmp.path],
        excludes: GlobSet(const <String>[]),
        useGitignore: false,
        excludeWorktrees: exclude,
      );

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('wt_test');
    // Main root has a real .git directory.
    Directory(p.join(tmp.path, '.git')).createSync();
    write('lib/a.dart', 'void a() {}');
    // Linked worktree: .git is a file pointing into .git/worktrees/.
    write('wt/.git', 'gitdir: /repo/.git/worktrees/wt\n');
    write('wt/lib/b.dart', 'void b() {}');
    // Submodule: .git file points into .git/modules/, must never be skipped.
    write('sub/.git', 'gitdir: ../.git/modules/sub\n');
    write('sub/c.dart', 'void c() {}');
  });

  tearDown(() => tmp.deleteSync(recursive: true));

  test('default keeps worktree files', () {
    expect(walk(), containsAll(<String>['lib/a.dart', 'wt/lib/b.dart']));
  });

  test('excludeWorktrees skips linked worktree only', () {
    final files = walk(exclude: true);
    expect(files, contains('lib/a.dart'));
    expect(files, contains('sub/c.dart'));
    expect(files, isNot(contains('wt/lib/b.dart')));
  });

  test('root that is itself a worktree is never excluded', () {
    Directory(p.join(tmp.path, '.git')).deleteSync();
    write('.git', 'gitdir: /repo/.git/worktrees/root\n');
    expect(walk(exclude: true), contains('lib/a.dart'));
  });

  test('isLinkedWorktree is false for dirs and missing .git', () {
    expect(isLinkedWorktree(tmp.path), isFalse);
    expect(isLinkedWorktree(p.join(tmp.path, 'lib')), isFalse);
  });

  test('config key defaults off and parses true', () {
    expect(const ScanConfig().excludeWorktrees, isFalse);
    write('saropa_scan.yaml', 'excludeWorktrees: true\n');
    expect(ScanConfig.load(tmp.path).excludeWorktrees, isTrue);
  });
}
