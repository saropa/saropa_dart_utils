/// Pins the `catalog --refresh` refusal that the VS Code extension matches by
/// text; rewording it would turn "Refresh Catalog" back into a failure.
library;

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:saropa_scan/saropa_scan.dart';
import 'package:test/test.dart';

/// The extension folder as seen from the scanner package root.
final String _extensionDir = p.join('..', '..', 'extension');

/// Runs `catalog --refresh` where no library source exists and returns the
/// exit code and stderr text.
Future<(int, String)> _refuse() async {
  // A catalog directory in the system temp dir has no library above it.
  final tmp = Directory.systemTemp.createTempSync('saropa_refresh_');
  addTearDown(() => tmp.deleteSync(recursive: true));
  final err = StringBuffer();
  final code = await runCli(
    <String>['catalog', '--refresh', '--catalog-dir', tmp.path],
    out: StringBuffer(),
    err: err,
  );
  return (code, '$err'.trim());
}

void main() {
  test('refusal without library source keeps its exact text', () async {
    final (code, err) = await _refuse();
    expect(code, 2);
    expect(err, 'Cannot find the library lib/ directory; pass --lib.');
  });

  test(
    'refusal contains the text the extension matches on',
    () async {
      final (_, err) = await _refuse();
      // Read the extension's constant so the two sides cannot drift apart.
      final client = File(
        p.join(_extensionDir, 'src', 'core', 'scanner-client.ts'),
      ).readAsStringSync();
      final match =
          RegExp("const NO_LIBRARY_SOURCE = '([^']+)'").firstMatch(client);
      expect(match, isNotNull, reason: 'NO_LIBRARY_SOURCE not found');
      expect(err, contains(match!.group(1)));
    },
    // The scanner source also ships alone (bundled in the VSIX, or copied out
    // for a build), where there is no extension to compare against.
    skip: Directory(_extensionDir).existsSync()
        ? false
        : 'extension folder not present next to the scanner package',
  );
}
