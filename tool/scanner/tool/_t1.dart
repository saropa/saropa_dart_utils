import 'dart:io';
import 'package:saropa_scan/src/inline/inline.dart';
void main(List<String> a) {
  final ix = FnIndex('lib');
  for (final f in Directory(a[0]).listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
    ix.addSource(f.path.replaceFirst(a[0], ''), f.readAsStringSync());
  }
  ix.finish();
  final ex = Expander(ix);
  var n = 0, comp = 0;
  for (final f in ix.fns) { n++; final e = ex.expand(f, 1); if (e.inlined.isNotEmpty) { comp++; if (comp<=40) print('${f.id} <= ${e.inlined.map((s)=>s.split("#").last).join(",")}'); } }
  print('fns=$n composite=$comp recursive=${ix.recursive.length}');
}
