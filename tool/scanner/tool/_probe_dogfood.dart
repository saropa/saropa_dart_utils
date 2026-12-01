import 'dart:convert';
import 'dart:io';
import 'package:saropa_scan/saropa_scan.dart';

void main(List<String> a) {
  final dir = Directory(a.isNotEmpty ? a[0] : 'assets/catalog');
  final entries = loadCatalog(dir);
  final m = CatalogMatcher(entries);
  final src = File('/dev/stdin').readAsStringSync();
  for (final s in src.split('\n----\n')) {
    final fs = m.scanSource(s, 'lib/t.dart');
    stdout.writeln('>> ${s.trim().split('\n').first}');
    for (final f in fs) {
      stdout.writeln('   ${f.ruleId} ${f.confidence} ${f.fix?.safety} => ${f.fix?.edits.map((e) => e.newText).join(' | ')}');
    }
    if (fs.isEmpty) stdout.writeln('   (none)');
  }
}
