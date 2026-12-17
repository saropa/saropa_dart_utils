/// Undo journal under `<root>/.saropa/scan/undo/<runId>/`.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math' show Random;

import 'package:path/path.dart' as p;
import '../state_dir.dart' show migrateLegacyState, stateDirName;

/// FNV-1a 64-bit over [bytes], hex encoded. Change detection, not security.
String fnv64(List<int> bytes) {
  int h = 0xcbf29ce484222325;
  for (final int b in bytes) {
    h ^= b;
    h = (h * 0x100000001b3) & 0xFFFFFFFFFFFFFFFF;
  }
  return h.toUnsigned(64).toRadixString(16).padLeft(16, '0');
}

/// Thrown when a path would escape the project root or traverse a symlink.
class UnsafePathException extends FileSystemException {
  UnsafePathException(super.message, String super.path);
}

/// Resolves [path] (absolute, or relative to [root]) to a real path under
/// [root], verifying that no component below the root is a symlink/junction
/// (unless [allowSymlink]) and that the result cannot leave the real root.
/// Missing trailing components are allowed (new files). Throws
/// [UnsafePathException] otherwise.
int _tmpCounter = 0;

/// Output path chosen by the USER on the command line (`--output`, `--write-baseline`,
/// `--badge` ...). Inside the project root it must pass [safeProjectPath] (no symlink
/// components, so a planted `.saropa/scan` symlink cannot redirect the write). An
/// explicit ABSOLUTE path outside the root is the user's own decision and is allowed
/// (the destination itself may not be a symlink: [atomicWrite] refuses). A RELATIVE path
/// that escapes the root with `..` is refused. Do not use this for paths that come from
/// repository content (config files, catalogs): those must go through [safeProjectPath].
String userOutputPath(String root, String path) {
  final String rootAbs = p.normalize(p.absolute(root));
  final String abs = p.normalize(
    p.isAbsolute(path) ? path : p.join(rootAbs, path),
  );
  if (p.equals(rootAbs, abs) || p.isWithin(rootAbs, abs))
    return safeProjectPath(root, abs);
  if (!p.isAbsolute(path))
    throw UnsafePathException('relative path escapes the project root', path);
  return abs;
}

String _tmpSuffix() =>
    '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}${(_tmpCounter++).toRadixString(36)}${Random.secure().nextInt(1 << 30).toRadixString(36)}';

String safeProjectPath(String root, String path, {bool allowSymlink = false}) {
  final String rootAbs = p.normalize(p.absolute(root));
  final String abs = p.normalize(
    p.isAbsolute(path) ? path : p.join(rootAbs, path),
  );
  if (!p.isWithin(rootAbs, abs)) {
    throw UnsafePathException('path outside project root', path);
  }
  final String realRoot;
  try {
    realRoot = Directory(rootAbs).resolveSymbolicLinksSync();
  } on FileSystemException {
    throw UnsafePathException('project root does not exist', root);
  }
  String cur = realRoot;
  final List<String> segs = p.split(p.relative(abs, from: rootAbs));
  for (int i = 0; i < segs.length; i++) {
    cur = p.join(cur, segs[i]);
    final FileSystemEntityType t = FileSystemEntity.typeSync(
      cur,
      followLinks: false,
    );
    if (t == FileSystemEntityType.notFound) {
      cur = p.joinAll(<String>[cur, ...segs.sublist(i + 1)]);
      break;
    }
    if (t == FileSystemEntityType.link) {
      if (!allowSymlink)
        throw UnsafePathException('refusing to follow symlink', cur);
      String real;
      try {
        real =
            (FileSystemEntity.isDirectorySync(cur) ? Directory(cur) : File(cur))
                .resolveSymbolicLinksSync();
      } on FileSystemException {
        throw UnsafePathException('dangling symlink', cur);
      }
      if (!p.isWithin(realRoot, real))
        throw UnsafePathException('symlink leaves project root', cur);
      cur = real;
    }
  }
  if (!p.isWithin(realRoot, cur) && cur != realRoot)
    throw UnsafePathException('path outside project root', path);
  return cur;
}

/// Atomically replaces [path] with [bytes] (temp file + rename).
///
/// Never follows a symlink at the destination (or, with [root], anywhere
/// below it): such targets are refused unless [allowSymlink]. With [root] the
/// real path must stay inside the project root.
void atomicWrite(
  String path,
  List<int> bytes, {
  String? root,
  bool allowSymlink = false,
}) {
  String target = path;
  if (root != null) {
    target = safeProjectPath(root, path, allowSymlink: allowSymlink);
  } else if (FileSystemEntity.isLinkSync(path)) {
    if (!allowSymlink)
      throw UnsafePathException('refusing to write through symlink', path);
    target = File(path).resolveSymbolicLinksSync();
  }
  final File tmp = File('$target.${_tmpSuffix()}.saropa_tmp');
  try {
    // A pre-seeded temp symlink must not redirect the write: remove whatever
    // is there (deleting a link removes the link, not its target) and create
    // the file exclusively.
    if (FileSystemEntity.typeSync(tmp.path, followLinks: false) !=
        FileSystemEntityType.notFound) {
      Link(tmp.path).existsSync()
          ? Link(tmp.path).deleteSync()
          : tmp.deleteSync();
    }
    tmp.createSync(exclusive: true);
    tmp.writeAsBytesSync(bytes, flush: true);
    tmp.renameSync(target);
  } on Object {
    if (FileSystemEntity.typeSync(tmp.path, followLinks: false) !=
        FileSystemEntityType.notFound) {
      try {
        tmp.deleteSync();
      } on Object {
        // best effort
      }
    }
    rethrow;
  }
}

/// Undo directory. Migrates a legacy `.saropa_scan` first: `fix --undo` can be
/// the first command run after an upgrade and must still find old journals
/// (it does not go through `statePath`, which is what normally migrates).
Directory undoRoot(String root) {
  migrateLegacyState(root);
  return Directory(p.join(root, stateDirName, 'undo'));
}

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
  // `.saropa/scan` lives in the (untrusted) repo: never write backups through
  // a symlink planted there.
  safeProjectPath(root, p.join(stateDirName, 'undo', id));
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
  migrateLegacyState(
      root); // before the path check so legacy journals are found
  safeProjectPath(root, p.join(stateDirName, 'undo'));
  final Directory ur = undoRoot(root);
  if (!ur.existsSync()) throw StateError('No undo journal in ${ur.path}');
  Directory? dir;
  if (runId != null) {
    if (!_safeId.hasMatch(runId))
      throw StateError('Invalid undo run id "$runId"');
    dir = Directory(p.join(ur.path, runId));
    if (!dir.existsSync()) throw StateError('Unknown undo run "$runId"');
  } else {
    final List<String> ids = ur
        .listSync(followLinks: false)
        .whereType<Directory>()
        .map((Directory d) => p.basename(d.path))
        .where(_safeId.hasMatch)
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
  if (FileSystemEntity.isLinkSync(dir.path))
    throw StateError('Undo run directory is a symlink');
  final Map<String, dynamic> m = _manifest(dir);
  if (m['undone'] == true) {
    throw StateError('Run "${m['runId']}" was already undone');
  }
  // The manifest is untrusted input: validate every entry before touching
  // anything, so a hostile manifest restores nothing.
  final Object? rawFiles = m['files'];
  if (rawFiles is! List<dynamic> || rawFiles.length > 100000)
    throw StateError('Invalid undo manifest: files');
  final String realDir = dir.resolveSymbolicLinksSync();
  final List<({String target, String rel, File backup, Map<String, dynamic> f})>
      plan =
      <({String target, String rel, File backup, Map<String, dynamic> f})>[];
  for (final Object? raw in rawFiles) {
    if (raw is! Map<String, dynamic>)
      throw StateError('Invalid undo manifest: entry');
    final Object? rel = raw['path'];
    final Object? bak = raw['backup'];
    if (rel is! String ||
        bak is! String ||
        !_isSafeRel(rel) ||
        !_isSafeRel(bak)) {
      throw StateError(
        'Invalid undo manifest: unsafe path "$rel" / backup "$bak"',
      );
    }
    final String target;
    final String backupPath;
    try {
      target = safeProjectPath(root, rel);
      backupPath = safeProjectPath(realDir, bak);
    } on UnsafePathException catch (e) {
      throw StateError('Invalid undo manifest: ${e.message} (${e.path})');
    }
    final File backup = File(backupPath);
    if (!backup.existsSync()) throw StateError('Missing backup for $rel');
    if (raw['beforeHash'] is String &&
        fnv64(backup.readAsBytesSync()) != raw['beforeHash']) {
      throw StateError('Backup for $rel does not match its recorded hash');
    }
    plan.add((target: target, rel: rel, backup: backup, f: raw));
  }
  if (!force) {
    final List<String> changed = <String>[];
    for (final e in plan) {
      final File cur = File(e.target);
      if (!cur.existsSync() ||
          fnv64(cur.readAsBytesSync()) != e.f['afterHash']) {
        changed.add(e.rel);
      }
    }
    if (changed.isNotEmpty) {
      throw StateError(
        'Files modified since the fix run (use force): '
        '${changed.join(', ')}',
      );
    }
  }
  for (final e in plan) {
    atomicWrite(e.target, e.backup.readAsBytesSync(), root: root);
  }
  m['undone'] = true;
  File(p.join(dir.path, 'manifest.json'))
      .writeAsStringSync(const JsonEncoder.withIndent('  ').convert(m));
}

final RegExp _safeId = RegExp(r'^[A-Za-z0-9][A-Za-z0-9_.-]{0,63}$');

/// Relative, forward/back-slash path with no `..`, no absolute/drive/UNC form,
/// no NUL.
bool _isSafeRel(String s) {
  if (s.isEmpty || s.length > 1024 || s.contains('\u0000')) return false;
  final String n = s.replaceAll(r'\', '/');
  if (n.startsWith('/') ||
      RegExp(r'^[A-Za-z]:').hasMatch(n) ||
      n.startsWith('~')) return false;
  return !n.split('/').contains('..');
}

const int _maxManifestBytes = 16 * 1024 * 1024;

Map<String, dynamic> _manifest(Directory dir) {
  final File f = File(p.join(dir.path, 'manifest.json'));
  if (FileSystemEntity.isLinkSync(f.path))
    throw StateError('manifest.json is a symlink');
  if (f.lengthSync() > _maxManifestBytes)
    throw StateError('manifest.json too large');
  final Object? j = jsonDecode(f.readAsStringSync());
  if (j is! Map<String, dynamic>) throw StateError('Invalid undo manifest');
  return j;
}
