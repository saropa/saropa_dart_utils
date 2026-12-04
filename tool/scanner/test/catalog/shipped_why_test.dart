import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:saropa_scan/saropa_scan.dart';
import 'package:test/test.dart';

/// Contract for the shipped catalog: every rule that can fire states why.
///
/// Users asked why a rule fires, so a matchable rule without a reason is a
/// defect. The reason is written once per id (single source of truth), so two
/// different texts for one id mean one of them is stale.
void main() {
  late Directory dir;

  setUpAll(() async {
    dir = await defaultCatalogDir();
  });

  test('every matchable rule id carries a non-empty why ending in a period',
      () {
    final entries = loadCatalog(dir);
    final missing = <String>{
      for (final e in entries)
        // Inheritance has already run, so an empty why means no entry of the
        // id, in any file, carries one.
        if (e.isMatchable && e.why.isEmpty) e.id,
    };
    expect(missing, isEmpty, reason: 'rule ids without why: $missing');
    final unterminated = <String>{
      for (final e in entries)
        // A full sentence: the message continues with "Replace with ...".
        if (e.isMatchable && !e.why.endsWith('.')) e.id,
    };
    expect(unterminated, isEmpty, reason: 'why must end with a period');
  });

  test('no rule id has two different why values across the seed files', () {
    // Read raw JSON: after loading, inheritance would hide which entry wrote
    // which text.
    final byId = <String, Set<String>>{};
    final files = dir
        .listSync()
        .whereType<File>()
        .where((f) => p.extension(f.path) == '.json');
    for (final f in files) {
      final decoded = jsonDecode(f.readAsStringSync());
      // Non-catalog documents (verification.json, indexes) have no entries list.
      if (decoded is! Map || decoded['entries'] is! List) continue;
      for (final e in (decoded['entries'] as List).cast<Map>()) {
        final why = ((e['why'] as String?) ?? '').trim();
        if (why.isEmpty) continue;
        (byId[e['id'] as String] ??= <String>{}).add(why);
      }
    }
    final conflicts = <String>[
      for (final e in byId.entries)
        if (e.value.length > 1) e.key,
    ];
    expect(conflicts, isEmpty, reason: 'ids with conflicting why: $conflicts');
  });
}
