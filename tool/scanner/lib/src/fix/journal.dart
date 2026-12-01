/// Undo journal under `<root>/.saropa_scan/undo/<runId>/`.
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// FNV-1a 64-bit over [bytes], hex encoded. Change detection, not security.
String fnv64(List<int> bytes) {
  int h = 0xcbf29ce484222325;
  for (final int b in bytes) {
    h ^= b;
    h = (h * 0x100000001b3) & 0xFFFFFFFFFFFFFFFF;
  }
  return h.toUnsigned(64).toRadixString(16).padLeft(16, '0');
}

/// Atomically replaces [path] with [bytes] (temp file + rename).
void atomicWrite(String path, List<int> bytes) {
  String target = path;
  try {
    if (FileSystemEntity.isLinkSync(path)) {
      target = File(path).resolveSymbolicLinksSync();
    }
  } on FileSystemException {
    // fall back to the path itself
  }
  final File tmp = File('$target.saropa_tmp');
  try {
    tmp.writeAsBytesSync(bytes, flush: true);
    tmp.renameSync(target);
  } on Object {
    if (tmp.existsSync()) tmp.deleteSync();
    rethrow;
  }
}

Directory undoRoot(String root) =>
    Directory(p.join(root, '.saropa_scan', 'undo'));

/// Creates a journal directory holding the original bytes of [originals]
/// (root-relative path -> bytes) and the expected post-run hashes.
/// Returns the run id.
String writeJournal(
  String root,
  Map<String, List<int>> originals,
  Map<String, List<int>> afters,
) {
  final DateTime now = DateTime.now().toUtc();
  String two(int n) => n.toString().padLeft(2, '0');
  final String base = '${now.year}${two(now.month)}${two(now.day)}'
      'T${two(now.hour)}${two(now.minute)}${two(now.second)}'
      '${now.millisecond.toString().padLeft(3, '0')}';
  String id = base;
  int n = 1;
  while (Directory(p.join(undoRoot(root).path, id)).existsSync()) {
    id = '$base-${n++}';
  }
  final Directory dir = Directory(p.join(undoRoot(root).path, id))
    ..createSync(recursive: true);
  final List<Map<String, dynamic>> files = <Map<String, dynamic>>[];
  int i = 0;
  originals.forEach((String rel, List<int> bytes) {
    final String backup = 'files/${i++}.bak';
    File(p.join(dir.path, backup))
      ..createSync(recursive: true)
      ..writeAsBytesSync(bytes, flush: true);
    files.add(<String, dynamic>{
      'path': rel.replaceAll(r'\', '/'),
      'backup': backup,
      'beforeHash': fnv64(bytes),
      'afterHash': fnv64(afters[rel]!),
    });
  });
  File(p.join(dir.path, 'manifest.json')).writeAsStringSync(
    const JsonEncoder.withIndent('  ').convert(<String, dynamic>{
      'runId': id,
      'createdAt': now.toIso8601String(),
      'undone': false,
      'files': files,
    }),
    flush: true,
  );
  return id;
}

/// Restores a journal. Throws [StateError] if no journal exists or a file was
/// modified after the run (unless [force]). Nothing is restored in that case.
void restoreJournal(String root, {String? runId, bool force = false}) {
  final Directory ur = undoRoot(root);
  if (!ur.existsSync()) throw StateError('No undo journal in ${ur.path}');
  Directory? dir;
  if (runId != null) {
    dir = Directory(p.join(ur.path, runId));
    if (!dir.existsSync()) throw StateError('Unknown undo run "$runId"');
  } else {
    final List<String> ids = ur
        .listSync()
        .whereType<Directory>()
        .map((Directory d) => p.basename(d.path))
        .toList()
      ..sort();
    for (final String id in ids.reversed) {
      final Map<String, dynamic> m = _manifest(Directory(p.join(ur.path, id)));
      if (m['undone'] != true) {
        dir = Directory(p.join(ur.path, id));
        break;
      }
    }
    if (dir == null) throw StateError('Nothing to undo');
  }
  final Map<String, dynamic> m = _manifest(dir);
  if (m['undone'] == true) {
    throw StateError('Run "${m['runId']}" was already undone');
  }
  final List<Map<String, dynamic>> files =
      (m['files'] as List<dynamic>).cast<Map<String, dynamic>>();
  if (!force) {
    final List<String> changed = <String>[];
    for (final Map<String, dynamic> f in files) {
      final File cur = File(p.join(root, f['path'] as String));
      if (!cur.existsSync() || fnv64(cur.readAsBytesSync()) != f['afterHash']) {
        changed.add(f['path'] as String);
      }
    }
    if (changed.isNotEmpty) {
      throw StateError('Files modified since the fix run (use force): '
          '${changed.join(', ')}');
    }
  }
  for (final Map<String, dynamic> f in files) {
    final List<int> orig =
        File(p.join(dir.path, f['backup'] as String)).readAsBytesSync();
    atomicWrite(p.join(root, f['path'] as String), orig);
  }
  m['undone'] = true;
  File(p.join(dir.path, 'manifest.json'))
      .writeAsStringSync(const JsonEncoder.withIndent('  ').convert(m));
}

Map<String, dynamic> _manifest(Directory dir) => jsonDecode(
    File(p.join(dir.path, 'manifest.json')).readAsStringSync())
    as Map<String, dynamic>;
