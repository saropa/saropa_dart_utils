// Contract tests for every seed catalog file (BUG-039): each rule's `util`
// must name a real declaration in the library, and rules whose rewrite can
// fail to compile or change behavior must not be rated `safe`.
// Run from the scanner package root.
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// The library `lib/` next to the scanner, or null when the scanner is used
/// outside the repository (the resolution test then skips).
Directory? _libDir() {
  for (final path in <String>['../../lib', '../lib']) {
    final d = Directory(path);
    if (File(p.join(d.path, 'list', 'list_extensions.dart')).existsSync()) {
      return d;
    }
  }
  return null;
}

/// Raw entries of every `seeds*.json` file, tagged with the file name.
List<(String, Map<String, dynamic>)> _seedEntries() {
  final files = Directory('assets/catalog')
      .listSync()
      .whereType<File>()
      .where((f) => p.basename(f.path).startsWith('seeds'))
      .toList();
  return <(String, Map<String, dynamic>)>[
    for (final f in files)
      for (final e in ((jsonDecode(f.readAsStringSync())
              as Map<String, dynamic>)['entries'] as List<dynamic>)
          .cast<Map<String, dynamic>>())
        (p.basename(f.path), e),
  ];
}

/// Text of [file] plus its `part` files, since some extensions are declared
/// in a part (e.g. `RelativeTimeUtils`).
String _libraryText(File file) {
  final text = file.readAsStringSync();
  final parts = RegExp(r'''^part\s+'([^']+)';''', multiLine: true)
      .allMatches(text)
      .map((m) => File(p.join(file.parent.path, m.group(1)!)))
      .where((f) => f.existsSync())
      .map((f) => f.readAsStringSync());
  return <String>[text, ...parts].join('\n');
}

/// Null when [util] is declared in [text]; otherwise the reason it is not.
String? _unresolved(String util, String text) {
  final dot = util.indexOf('.');
  if (dot == -1) {
    // A top-level function: its name followed by optional type args and `(`.
    final fn = RegExp('\\b${RegExp.escape(util)}\\s*(<[^()]*>)?\\(');
    return fn.hasMatch(text) ? null : 'no function $util';
  }
  final type = util.substring(0, dot);
  final member = util.substring(dot + 1);
  final decl = RegExp('\\b(extension|class|enum|mixin)\\s+$type\\b');
  if (!decl.hasMatch(text)) return 'no declaration of $type';
  final use = RegExp('\\b${RegExp.escape(member)}\\b');
  return use.hasMatch(text) ? null : 'no member $member';
}

void main() {
  test('every seed util names a declaration in its import', () {
    final lib = _libDir();
    if (lib == null) {
      markTestSkipped('saropa_dart_utils lib/ not found next to the scanner');
      return;
    }
    final problems = <String>[];
    for (final (file, e) in _seedEntries()) {
      final util = (e['util'] as String?) ?? '';
      final import = (e['import'] as String?) ?? '';
      // Message-only entries (deprecation notices) name no util.
      if (util.isEmpty) continue;
      final rel = import.replaceFirst('package:saropa_dart_utils/', '');
      final f = File(p.join(lib.path, rel));
      if (!f.existsSync()) {
        problems.add('$file ${e['id']}: missing import $import');
        continue;
      }
      final why = _unresolved(util, _libraryText(f));
      if (why != null) problems.add('$file ${e['id']} ($util): $why');
    }
    expect(problems, isEmpty, reason: problems.join('\n'));
  });

  test('rules whose rewrite can break or change behavior are not safe', () {
    // BUG-039: each of these was `safe` although the rewrite can fail to
    // compile (nullable elements, sync closure) or return different values
    // (DST, unmodifiable list, URI delimiters).
    const reviewOnly = <String>{
      'iterable.countWhere',
      'string.splitIntoLines',
      'datetime.isYesterday',
      'datetime.isTomorrow',
      'url.removeQuery',
      'url.stripFragment',
    };
    final safe = <String>[
      for (final (file, e) in _seedEntries())
        if (reviewOnly.contains(e['id']) && e['safety'] == 'safe')
          '$file ${e['id']} ${e['pattern']}',
    ];
    expect(safe, isEmpty, reason: safe.join('\n'));
  });

  test('safe rules that need guards keep them', () {
    // Without these guards the safe rewrite yields bool? from a ?. receiver
    // (isEquals) or an await inside a sync closure (ensureKey).
    for (final (file, e) in _seedEntries()) {
      final guards = (e['guards'] as Map<String, dynamic>?) ?? const {};
      if (e['id'] == 'string.isEquals') {
        expect(guards['noNullAwareInReceiver'],
            containsAll(<String>[r'$1', r'$2']),
            reason: '$file ${e['pattern']}');
      }
      if (e['id'] == 'map.ensureKey') {
        expect(guards['holeHasNoAwait'], contains(r'$A'),
            reason: '$file ${e['pattern']}');
      }
    }
  });
}
