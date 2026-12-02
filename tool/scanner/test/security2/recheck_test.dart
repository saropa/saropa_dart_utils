import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:saropa_scan/src/provenance/comments.dart';
import 'package:saropa_scan/src/scan.dart';
import 'package:test/test.dart';

void main() {
  test(
      'S2-1 --changed-since value is passed to git as an option (git diff --output=FILE)',
      () {
    final d = Directory.systemTemp.createTempSync('s2a_');
    addTearDown(() => d.deleteSync(recursive: true));
    Process.runSync('git', ['init', '-q'], workingDirectory: d.path);
    File(p.join(d.path, 'a.dart')).writeAsStringSync('x\n');
    Process.runSync('git', ['add', '.'], workingDirectory: d.path);
    Process.runSync(
        'git',
        [
          '-c',
          'user.email=a@b',
          '-c',
          'user.name=a',
          'commit',
          '-qm',
          'i',
        ],
        workingDirectory: d.path);
    File(p.join(d.path, 'a.dart')).writeAsStringSync('y\n');
    final victim = p.join(d.path, 'victim.txt');
    File(victim).writeAsStringSync('PRECIOUS');
    gitChangedFiles(d.path, '--output=$victim', <String>[]);
    expect(
      File(victim).readAsStringSync(),
      'PRECIOUS',
      reason: 'victim overwritten by git diff --output',
    );
  });

  test('S2-2 comments strip follows a planted <file>.saropa_tmp symlink', () {
    final d = Directory.systemTemp.createTempSync('s2b_');
    addTearDown(() => d.deleteSync(recursive: true));
    final victim = File(p.join(d.path, 'victim.txt'))
      ..writeAsStringSync('PRECIOUS');
    final root = Directory(p.join(d.path, 'proj'))..createSync();
    final src = File(p.join(root.path, 'a.dart'));
    // find a provenance comment form via the library itself
    src.writeAsStringSync('// saropa_scan: replaced by foo\nvoid main() {}\n');
    Link('${src.path}.saropa_tmp').createSync(victim.path);
    try {
      stripCommentsInTree(root.path);
    } on Object catch (_) {}
    expect(
      victim.readAsStringSync(),
      'PRECIOUS',
      reason: 'victim overwritten through symlink',
    );
  });
}
