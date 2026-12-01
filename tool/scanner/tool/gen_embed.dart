// Regenerates lib/src/catalog/builtin_catalog.g.dart from assets/catalog/*.json.
// Usage (from tool/scanner): dart run tool/gen_embed.dart [catalogDir] [out.g.dart]
import 'dart:io';

import 'package:saropa_scan/src/catalog/embed_gen.dart';

void main(List<String> a) {
  final dir = Directory(a.isNotEmpty ? a[0] : 'assets/catalog');
  final out = File(
    a.length > 1 ? a[1] : 'lib/src/catalog/builtin_catalog.g.dart',
  );
  if (!dir.existsSync()) {
    stderr.writeln(
      'Catalog directory not found: ${dir.path} (run from tool/scanner)',
    );
    exit(2);
  }
  final n = writeBuiltinCatalog(dir, out);
  stdout.writeln('$n files -> ${out.path} (${out.lengthSync()} bytes)');
}
