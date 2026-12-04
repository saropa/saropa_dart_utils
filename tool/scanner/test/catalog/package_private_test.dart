// Guards that every scanner reader of a util library's lib/ ignores lib/src.
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:saropa_scan/src/catalog/catalog.dart';
import 'package:saropa_scan/src/libmatch/util_index_builder.dart';
import 'package:saropa_scan/src/package_private.dart';
import 'package:saropa_scan/src/tests_delta/util_index.dart';
import 'package:saropa_scan/src/verify/signatures.dart';
import 'package:test/test.dart';

void main() {
  late Directory root;
  late Directory lib;

  // A tiny package with one public file, one private file and one look-alike.
  setUpAll(() {
    root = Directory.systemTemp.createTempSync('package_private');
    lib = Directory(p.join(root.path, 'lib'));
    void put(String rel, String text) {
      File(p.join(lib.path, rel))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(text);
    }

    put('src/graph/hidden.dart',
        'typedef Hidden = int;\nint hiddenTop() => 1;\n');
    put('graph/src_utils.dart', 'int lookAlike() => 2;\n');
    put('graph/shown.dart', 'int shownTop() => 3;\n');
  });

  tearDownAll(() => root.deleteSync(recursive: true));

  test('no public file of the util library exports or parts a lib/src file',
      () {
    // Tests run from tool/scanner, two levels below the library root.
    final Directory util = Directory(p.join('..', '..', 'lib'));
    final RegExp reexposes = RegExp(
      r'''^\s*(export|part)\s+['"]([^'"]*[/:])?src/''',
      multiLine: true,
    );
    // Proves the pattern catches both forms, so an empty result is meaningful.
    expect(reexposes.hasMatch("export '../src/a.dart';"), isTrue);
    expect(reexposes.hasMatch("part 'src/a.dart';"), isTrue);
    expect(reexposes.hasMatch("export 'package:x/src/a.dart';"), isTrue);
    expect(reexposes.hasMatch("import '../src/a.dart';"), isFalse);
    final List<File> public = util
        .listSync(recursive: true)
        .whereType<File>()
        .where((File f) => f.path.endsWith('.dart'))
        .where(
            (File f) => !isPackagePrivate(p.relative(f.path, from: util.path)))
        .toList();
    expect(public, isNotEmpty);
    final List<String> offenders = <String>[
      for (final File f in public)
        if (reexposes.hasMatch(f.readAsStringSync())) f.path,
    ];
    expect(offenders, isEmpty);
  });

  test('isPackagePrivate matches only the top-level src directory', () {
    expect(isPackagePrivate('src/a.dart'), isTrue);
    expect(isPackagePrivate(r'src\a.dart'), isTrue);
    expect(isPackagePrivate('graph/src_utils.dart'), isFalse);
    expect(isPackagePrivate('src_utils.dart'), isFalse);
  });

  test('the catalog, the util index and the test index skip lib/src', () {
    final Matcher publicOnly =
        unorderedEquals(<String>['lookAlike', 'shownTop']);
    expect(generateCatalog(lib).map((e) => e.util), publicOnly);
    expect(LibIndexBuilder().build(lib.path).members.map((m) => m.name),
        publicOnly);
    expect(declaredMembers(lib), publicOnly);
  });

  test('signature lookup never names a lib/src file but keeps its typedefs',
      () {
    final SigIndex sigs = SigIndex(root.path, 'demo');
    expect(sigs.filesDeclaring('hiddenTop'), isEmpty);
    expect(sigs.filesDeclaring('shownTop'), hasLength(1));
    expect(sigs.typedefs.keys, contains('Hidden'));
  });
}
