// Regenerates assets/catalog/util_tests_index.json from the saropa_dart_utils test suite.
// Usage (from tool/scanner): dart run tool/gen_util_tests_index.dart [utilRoot] [out.json]
// Run at `catalog --refresh` time on a checkout of the utils repo; the scanner ships the result
// because user machines do not have the util tests.
import 'dart:convert';
import 'dart:io';

import 'package:saropa_scan/src/tests_delta/util_index.dart';

void main(List<String> a) {
  final root = a.isNotEmpty ? a[0] : '../..';
  final out = File(a.length > 1 ? a[1] : 'assets/catalog/$utilTestsIndexFile');
  if (!Directory('$root/test').existsSync()) {
    stderr.writeln(
      'No test/ directory under $root (pass the saropa_dart_utils checkout as the first argument).',
    );
    exit(2);
  }
  final idx = buildUtilTestsIndex(root);
  out.parent.createSync(recursive: true);
  out.writeAsStringSync(jsonEncode(idx.toJson()));
  stdout.writeln(
    '${idx.members.length} members, ${idx.caseCount} cases, version ${idx.utilVersion} -> ${out.path} (${out.lengthSync()} bytes)',
  );
}
