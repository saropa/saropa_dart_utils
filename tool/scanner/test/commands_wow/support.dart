import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:saropa_scan/saropa_scan.dart';

/// Result of one in-process CLI run.
class Run {
  Run(this.code, this.out, this.err);
  final int code;
  final String out;
  final String err;
  Map<String, dynamic> get json => jsonDecode(out) as Map<String, dynamic>;
}

Future<Run> cli(List<String> args) async {
  final StringBuffer o = StringBuffer();
  final StringBuffer e = StringBuffer();
  final int code = await runCli(args, out: o, err: e);
  return Run(code, o.toString(), e.toString());
}

/// Copies `tool/scanner/demo` to a fresh temp directory (the scanner writes
/// `.saropa_scan/` into the project it scans).
Directory copyDemo() {
  final Directory dst = Directory.systemTemp.createTempSync('wow_demo');
  void copy(Directory from, Directory to) {
    for (final FileSystemEntity e in from.listSync(followLinks: false)) {
      final String name = p.basename(e.path);
      if (name == '.saropa_scan' || name == '.dart_tool') continue;
      if (e is Directory) {
        copy(e, Directory(p.join(to.path, name))..createSync(recursive: true));
      } else if (e is File) {
        e.copySync(p.join(to.path, name));
      }
    }
  }

  copy(Directory('demo'), dst);
  return dst;
}

/// A file with one replaceable snippet (copied from the demo's example).
const String extraSnippet = '''
String firstOrBlank(List<String?> names) {
  return names.first ?? '';
}
''';
