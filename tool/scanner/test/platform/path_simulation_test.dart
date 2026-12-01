// Simulates Windows/macOS path behaviour on any host via package:path contexts.
import 'package:path/path.dart' as p;
import 'package:saropa_scan/src/discovery.dart';
import 'package:test/test.dart';

void main() {
  final win = p.Context(style: p.Style.windows);
  final posix = p.Context(style: p.Style.posix);

  group('relPosix (JSON "file" must be root-relative with /)', () {
    test('windows backslash paths become posix', () {
      expect(
        relPosix(r'C:\repo', r'C:\repo\lib\src\a.dart', context: win),
        'lib/src/a.dart',
      );
    });
    test('windows drive-letter case and separators are insensitive', () {
      expect(
        relPosix(r'C:\repo', r'c:\REPO\lib\a.dart', context: win),
        'lib/a.dart',
      );
      expect(
        relPosix(r'c:/repo/', r'C:\repo\lib\a.dart', context: win),
        'lib/a.dart',
      );
    });
    test('UNC paths', () {
      expect(
        relPosix(
          r'\\server\share\repo',
          r'\\server\share\repo\lib\a.dart',
          context: win,
        ),
        'lib/a.dart',
      );
    });
    test('file on another drive / share is rejected by the ".." guard', () {
      expect(
        relPosix(r'C:\repo', r'D:\other\a.dart', context: win),
        startsWith('..'),
      );
      expect(
        relPosix(r'\\s\share', r'\\other\share\a.dart', context: win),
        startsWith('..'),
      );
    });
    test('root itself is "."', () {
      expect(relPosix(r'C:\repo', r'C:\repo', context: win), '.');
    });
    test('posix colon in file name is not mistaken for a drive', () {
      expect(relPosix('/r', '/r/a:b.dart', context: posix), 'a:b.dart');
    });
    test('result never contains a backslash for windows inputs', () {
      for (final f in [
        r'C:\repo\a b\c.dart',
        r'C:\repo\.\x\..\y.dart',
        r'C:\repo\very\deep\dir\z.dart',
      ]) {
        expect(relPosix(r'C:\repo', f, context: win), isNot(contains(r'\')));
      }
    });
  });

  group('GlobSet with windows-authored globs', () {
    test('backslash globs match posix relative paths', () {
      final g = GlobSet([r'lib\gen\**', r'.\build', r'test\*.g.dart']);
      expect(g.matches('lib/gen/a.dart'), isTrue);
      expect(g.matchesDir('lib/gen'), isTrue);
      expect(g.matches('build/x.dart'), isTrue);
      expect(g.matches('test/a.g.dart'), isTrue);
      expect(g.matches('lib/other/a.dart'), isFalse);
    });
    test('trailing whitespace from CRLF-edited lists is tolerated', () {
      final g = GlobSet(['lib/gen/**\r', ' build/ ']);
      expect(g.matches('lib/gen/a.dart'), isTrue);
      expect(g.matches('build/a.dart'), isTrue);
    });
    // Documented behaviour (see plans/scanner/PLATFORM_REVIEW.md): matching is
    // case-sensitive, which differs from git on case-insensitive filesystems.
    test('matching is case-sensitive today (macOS/Windows divergence)', () {
      expect(GlobSet(['Lib/**']).matches('lib/a.dart'), isFalse);
    });
  });

  group('gitignore parsing', () {
    test('CRLF lines', () {
      final g = GitignoreFile.parse(
        'build/\r\n*.g.dart\r\n# c\r\n!keep.g.dart\r\n',
      );
      expect(g.verdict('build', true), isTrue);
      expect(g.verdict('x.g.dart', false), isTrue);
      expect(g.verdict('keep.g.dart', false), isFalse);
    });
    test('leading BOM does not break the first rule', () {
      final g = GitignoreFile.parse('\uFEFFbuild/\r\nout\r\n');
      expect(g.verdict('build', true), isTrue);
      expect(g.verdict('out', false), isTrue);
    });
    test('nested base is posix even for windows-looking input', () {
      final g = GitignoreFile.parse('gen/\r\n', base: 'pkg/a');
      expect(g.verdict('pkg/a/gen', true), isTrue);
      expect(g.verdict('gen', true), isNull);
    });
  });
}
