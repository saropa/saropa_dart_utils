/// Builds a library-duplication corpus from HAND-WRITTEN re-implementations
/// (`bench/human/cases.dart.txt`) instead of mutation-generated copies, in the
/// format `score_lib.dart` reads. These cases do not share the generator's
/// normaliser path, so they test whether an engine finds code that merely
/// does the same thing with another structure.
///
///   dart run bench/bin/inject_human.dart --out /tmp/humanbench --lib ../../lib
library;

import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:saropa_scan/src/libmatch/libmatch.dart';

void main(List<String> argv) {
  final p = ArgParser()
    ..addOption('out', mandatory: true)
    ..addOption('lib', defaultsTo: '../../lib')
    ..addOption('cases', defaultsTo: 'bench/human/cases.dart.txt');
  final a = p.parse(argv);
  final data = LibIndexBuilder().build(a['lib'] as String);
  final text = File(a['cases'] as String).readAsStringSync();
  final head = RegExp(
    r'^// @@ (H\d+) \| ([^|]+) \| ([^|]+) \| (.*)$',
    multiLine: true,
  );
  final ms = head.allMatches(text).toList();
  final out = Directory(a['out'] as String);
  if (out.existsSync()) out.deleteSync(recursive: true);
  Directory('${out.path}/corpus/lib/human').createSync(recursive: true);
  File('${out.path}/corpus/pubspec.yaml').writeAsStringSync(
    'name: humanbench_project\npublish_to: none\nenvironment:\n  sdk: ">=3.5.0 <4.0.0"\n',
  );
  final code = StringBuffer(
    '// Hand-written cases (bench/human/cases.dart.txt). Does not import saropa_dart_utils.\n\n',
  );
  var line = 3;
  final entries = <Map<String, dynamic>>[];
  for (var i = 0; i < ms.length; i++) {
    final m = ms[i];
    final id = m.group(1)!;
    final want = m.group(2)!.trim();
    UtilMember? mem;
    for (final u in data.members) {
      final q = u.container.isEmpty ? u.name : '${u.container}.${u.name}';
      if (q == want) {
        mem = u;
        break;
      }
    }
    if (mem == null) {
      stderr.writeln('$id: member $want not found in the index');
      continue;
    }
    final bodyStart = m.end;
    final bodyEnd = i + 1 < ms.length ? ms[i + 1].start : text.length;
    final body = text.substring(bodyStart, bodyEnd).trim();
    code.writeln('// ---- case $id ----');
    line++;
    final start = line;
    code.writeln(body);
    line += '\n'.allMatches(body).length + 1;
    final end = line - 1;
    code.writeln();
    line++;
    entries.add(<String, dynamic>{
      'id': id,
      'file': 'lib/human/cases_1.dart',
      'startLine': start,
      'endLine': end,
      'operator': 'human',
      'type': 'T4',
      'expect': 'match',
      'style': m.group(4)!.trim(),
      'member': <String, dynamic>{
        'id': mem.id.contains('(')
            ? mem.id.substring(0, mem.id.indexOf('('))
            : mem.id,
        'name': mem.name,
        'container': mem.container,
        'category': mem.category,
      },
      'import': mem.importUri,
      'expectedCall': m.group(3)!.trim(),
    });
  }
  File('${out.path}/corpus/lib/human/cases_1.dart')
      .writeAsStringSync(code.toString());
  File('${out.path}/truth.json').writeAsStringSync(
    const JsonEncoder.withIndent(' ')
        .convert(<String, dynamic>{'entries': entries}),
  );
  stdout.writeln('wrote ${entries.length} human cases to ${out.path}');
}
