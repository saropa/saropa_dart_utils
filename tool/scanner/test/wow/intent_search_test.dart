import 'dart:io';

import 'package:saropa_scan/src/wow/intent_search.dart';
import 'package:test/test.dart';

const String md = '''
### `string/string_extensions.dart`

| Symbol | Kind | Description |
|--------|------|-------------|
| `StringExt` on `String` | extension | ext |
| `isNullOrEmpty` | getter | Extension method to check if a [String] is null or empty. |
| `nullIfEmpty` | method | Returns `null` if the string is empty or contains only whitespace. |
| `toString` | method |  |

### `list/list_utils.dart`

| Symbol | Kind | Description |
|--------|------|-------------|
| `unique` | method | Removes duplicate items from the list. |
''';

void main() {
  test('parse skips noise and keeps path', () {
    final List<CatalogDoc> d = parseCapabilities(md);
    expect(d.map((CatalogDoc x) => x.symbol), <String>[
      'StringExt',
      'isNullOrEmpty',
      'nullIfEmpty',
      'unique',
    ]);
    expect(
      d[1].importLine,
      "import 'package:saropa_dart_utils/string/string_extensions.dart';",
    );
  });

  test('tokenize camelCase + stem + synonyms', () {
    expect(tokenize('nullIfEmpty'), <String>['null', 'empty']);
    expect(tokenize('blank strings'), <String>['empty']);
    expect(tokenize('trim it'), <String>['trim', 'whitespace']);
  });

  test('natural-language queries rank sensible hits first', () {
    final IntentIndex idx = IntentIndex(parseCapabilities(md));
    expect(
      idx.search('null if blank or only whitespace').first.doc.symbol,
      'nullIfEmpty',
    );
    expect(idx.search('remove duplicates').first.doc.symbol, 'unique');
    expect(idx.search('check null or blank').first.doc.symbol, 'isNullOrEmpty');
    expect(idx.search('zzzz qqqq'), isEmpty);
    expect(idx.search(''), isEmpty);
  });

  test('works on the real CAPABILITIES.md', () {
    final File f = File('../../CAPABILITIES.md');
    if (!f.existsSync()) return; // run from tool/scanner
    final IntentIndex idx = IntentIndex(
      parseCapabilities(f.readAsStringSync()),
    );
    expect(idx.docs.length, greaterThan(1000));
    final List<SearchHit> h = idx.search('truncate string with ellipsis', k: 5);
    expect(
      h.map((SearchHit x) => x.doc.symbol).join(','),
      contains('truncateWithEllipsis'),
    );
  });
  // Regression: "trim and null if empty" must surface the String variant of
  // nullIfEmpty near the top on the real catalog, where the same name also
  // exists on List and Map. The "trim" token (string-only hint) plus the
  // name-phrase boost are what keep the String variant ahead of them.
  test('real catalog: "trim and null if empty" ranks String.nullIfEmpty', () {
    final File f = File('../../CAPABILITIES.md');
    if (!f.existsSync()) return; // run from tool/scanner
    final IntentIndex idx = IntentIndex(
      parseCapabilities(f.readAsStringSync()),
    );
    final List<SearchHit> h = idx.search('trim and null if empty', k: 4);
    expect(
      h.any(
        (SearchHit x) =>
            x.doc.symbol == 'nullIfEmpty' &&
            x.doc.path == 'string/string_extensions.dart',
      ),
      isTrue,
    );
  });

}
