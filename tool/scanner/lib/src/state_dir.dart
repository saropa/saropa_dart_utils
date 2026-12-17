/// The single gateway to `<root>/.saropa/scan/` (caches, run log, history,
/// last_run, share, watch, provenance manifests, report outputs).
///
/// The directory lives inside the (possibly hostile) scanned repository, so
/// every read and write goes through here: a symlinked `.saropa/scan`, a
/// symlinked file or directory below it, or a path that leaves the real
/// project root is refused (reads return null, writes return false; nothing
/// throws on refusal). Writes use an exclusive-create temp file with a random
/// suffix and an atomic rename (`atomicWrite`).
///
/// Cache integrity: [sealBody] / [verifySeal] tag cache entries with an
/// HMAC-SHA256 keyed by a per-user secret that lives OUTSIDE the repository
/// (user cache dir). A cache committed to a repo cannot carry valid tags.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math' show Random;

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'fix/journal.dart'
    show UnsafePathException, atomicWrite, safeProjectPath;
import 'governor/platform.dart' show machineCacheDir;

/// Shared per-project parent directory (`<root>/.saropa/`). Other Saropa tools
/// keep their own data in sibling entries, so the scanner only ever touches
/// its own `scan` child and never lists, rewrites or deletes anything else.
const String stateParentDirName = '.saropa';

/// Scanner-owned child of [stateParentDirName].
const String stateLeafDirName = 'scan';

/// Per-project state directory, relative to the project root (POSIX
/// separators; `p.join` / `p.split` normalise them on Windows). SINGLE SOURCE
/// OF TRUTH: every other path to the state dir derives from this constant.
const String stateDirName = '$stateParentDirName/$stateLeafDirName';

/// Pre-2.4 location of the state directory (`<root>/.saropa_scan`). Only the
/// migration and the ignore/exclude lists may still name it.
const String legacyStateDirName = '.saropa_scan';

/// Roots whose legacy directory was already migrated (or checked) this
/// process: keeps [migrateLegacyState] to one cheap check per root because
/// [statePath] runs on every state read and write.
final Set<String> _migratedRoots = <String>{};

/// Test hook: forget which roots were migrated so a test can re-run it.
void resetStateMigrationForTests() => _migratedRoots.clear();

/// Moves `<root>/.saropa_scan` to `<root>/.saropa/scan` once per root.
///
/// Rules (WHY: the scanner relocated its state dir; users must not lose
/// caches/history, and a hostile repo must not steer the move):
/// - the legacy entry must be a REAL directory; a symlink/junction/file is
///   ignored (never followed), matching the [safeProjectPath] refusal rules;
/// - `.saropa` must be a real directory or absent; a symlinked `.saropa`
///   aborts the migration;
/// - new dir absent: rename the whole directory (copy+delete only when the
///   rename fails, e.g. across volumes);
/// - both exist: only legacy entries MISSING in the new dir are moved;
///   conflicts and symlinked entries are left where they are;
/// - never throws: a failed migration just leaves the legacy dir in place.
void migrateLegacyState(String root) {
  try {
    final String rootAbs = p.normalize(p.absolute(root));
    if (!_migratedRoots.add(rootAbs)) return;
    final String old = p.join(rootAbs, legacyStateDirName);
    if (FileSystemEntity.typeSync(old, followLinks: false) !=
        FileSystemEntityType.directory) {
      return; // absent, a link or a file: nothing safe to migrate
    }
    final String parent = p.join(rootAbs, stateParentDirName);
    final FileSystemEntityType pt = FileSystemEntity.typeSync(
      parent,
      followLinks: false,
    );
    if (pt == FileSystemEntityType.notFound) {
      Directory(parent).createSync();
    } else if (pt != FileSystemEntityType.directory) {
      return; // `.saropa` is a symlink or file: refuse
    }
    final String fresh = p.join(rootAbs, stateDirName);
    final FileSystemEntityType nt = FileSystemEntity.typeSync(
      fresh,
      followLinks: false,
    );
    if (nt == FileSystemEntityType.notFound) {
      _moveEntry(old, fresh);
    } else if (nt == FileSystemEntityType.directory) {
      _mergeMissing(old, fresh);
    }
  } on Object {
    // Migration is best effort: never fail a scan because of it.
  }
}

/// Moves each direct child of [from] that does not exist in [to]; leaves
/// conflicts and symlinks alone, then removes [from] only if it became empty.
void _mergeMissing(String from, String to) {
  for (final FileSystemEntity e in Directory(from).listSync(
    followLinks: false,
  )) {
    final String dest = p.join(to, p.basename(e.path));
    if (e is Link) continue; // never follow or relocate links
    if (FileSystemEntity.typeSync(dest, followLinks: false) !=
        FileSystemEntityType.notFound) {
      continue; // conflict: the new location wins, legacy copy stays
    }
    _moveEntry(e.path, dest);
  }
  try {
    Directory(from).deleteSync(); // non-recursive: succeeds only when empty
  } on FileSystemException {
    // still holds conflicts / links: leave it
  }
}

/// Renames [from] to [to]; falls back to a link-skipping recursive copy
/// followed by deleting the source when the rename is not possible.
void _moveEntry(String from, String to) {
  final bool isDir =
      FileSystemEntity.typeSync(from, followLinks: false) ==
      FileSystemEntityType.directory;
  try {
    if (isDir) {
      Directory(from).renameSync(to);
    } else {
      File(from).renameSync(to);
    }
  } on FileSystemException {
    // Lost a race with another process that already created [to] (e.g. the
    // extension and CLI migrating at once): the winner's copy stands; falling
    // through would overwrite its newer files, then delete the source.
    if (FileSystemEntity.typeSync(to, followLinks: false) !=
        FileSystemEntityType.notFound) {
      return;
    }
    if (isDir) {
      _copyTree(from, to);
      Directory(from).deleteSync(recursive: true);
    } else {
      File(from).copySync(to);
      File(from).deleteSync();
    }
  }
}

/// Recursive copy that skips symlinks (a link inside the legacy dir is never
/// dereferenced or recreated).
void _copyTree(String from, String to) {
  Directory(to).createSync(recursive: true);
  for (final FileSystemEntity e in Directory(from).listSync(
    followLinks: false,
  )) {
    final String dest = p.join(to, p.basename(e.path));
    if (e is Directory) {
      _copyTree(e.path, dest);
    } else if (e is File) {
      e.copySync(dest);
    }
  }
}

/// Largest state file read back (cache files can be big, but not unbounded).
const int maxStateReadBytes = 256 * 1024 * 1024;

String _rel(String rel) => p.join(stateDirName, rel);

/// Validated absolute path of `<root>/.saropa/scan[/rel]`; throws
/// [UnsafePathException] for symlinks / escapes.
String statePath(String root, [String rel = '']) {
  // First touch of a root relocates a legacy `.saropa_scan` (memoised, never throws).
  migrateLegacyState(root);
  return safeProjectPath(root, rel.isEmpty ? stateDirName : _rel(rel));
}

/// True when [rel] below the state dir can be used safely (nothing refused).
bool stateUsable(String root, [String rel = '']) {
  try {
    statePath(root, rel);
    return true;
  } on FileSystemException {
    return false;
  }
}

/// Creates (if needed) and returns the validated directory `.saropa/scan/<rel>`; null when refused.
String? ensureStateDir(String root, [String rel = '']) {
  try {
    final path = statePath(root, rel);
    final t = FileSystemEntity.typeSync(path, followLinks: false);
    if (t == FileSystemEntityType.notFound) {
      Directory(path).createSync(recursive: true);
      return statePath(root, rel); // re-validate what was created
    }
    return t == FileSystemEntityType.directory ? path : null;
  } on FileSystemException {
    return null;
  }
}

/// Bytes of `.saropa/scan/<rel>`; null when missing, not a regular file, too big or refused.
List<int>? readStateBytes(
  String root,
  String rel, {
  int maxBytes = maxStateReadBytes,
}) {
  try {
    final path = statePath(root, rel);
    if (FileSystemEntity.typeSync(path, followLinks: false) !=
        FileSystemEntityType.file) return null;
    final f = File(path);
    if (f.lengthSync() > maxBytes) return null;
    return f.readAsBytesSync();
  } on FileSystemException {
    return null;
  }
}

/// UTF-8 text of `.saropa/scan/<rel>` (see [readStateBytes]); null on any problem.
String? readStateText(
  String root,
  String rel, {
  int maxBytes = maxStateReadBytes,
}) {
  final b = readStateBytes(root, rel, maxBytes: maxBytes);
  if (b == null) return null;
  try {
    return utf8.decode(b);
  } on FormatException {
    return null;
  }
}

/// Atomically writes `.saropa/scan/<rel>`; false when refused or failed (never throws).
bool writeStateBytes(String root, String rel, List<int> bytes) {
  try {
    final dir = rel.contains(RegExp(r'[\\/]')) ? p.dirname(rel) : '';
    if (ensureStateDir(root, dir) == null) return false;
    atomicWrite(_rel(rel), bytes, root: root);
    return true;
  } on FileSystemException {
    return false;
  }
}

/// UTF-8 variant of [writeStateBytes].
bool writeStateText(String root, String rel, String text) =>
    writeStateBytes(root, rel, utf8.encode(text));

/// Appends [text] to `.saropa/scan/<rel>` (run log); refuses links; false on failure.
bool appendStateText(String root, String rel, String text) {
  try {
    final dir = rel.contains(RegExp(r'[\\/]')) ? p.dirname(rel) : '';
    if (ensureStateDir(root, dir) == null) return false;
    final path = statePath(root, rel);
    final t = FileSystemEntity.typeSync(path, followLinks: false);
    if (t != FileSystemEntityType.file && t != FileSystemEntityType.notFound)
      return false;
    File(path).writeAsStringSync(text, mode: FileMode.append);
    return true;
  } on FileSystemException {
    return false;
  }
}

/// Deletes the regular files directly inside `.saropa/scan/<rel>` accepted by [test] (links are never followed).
void pruneStateFiles(String root, String rel, bool Function(String name) test) {
  try {
    final path = statePath(root, rel);
    if (FileSystemEntity.typeSync(path, followLinks: false) !=
        FileSystemEntityType.directory) return;
    for (final e in Directory(path).listSync(followLinks: false)) {
      final n = p.basename(e.path);
      if (e is File && test(n)) {
        try {
          e.deleteSync();
        } on FileSystemException {
          // ignore
        }
      }
    }
  } on FileSystemException {
    // ignore
  }
}

// ---------------------------------------------------------------- integrity

List<int>? _secret;
bool _secretTried = false;

/// Per-user secret outside any repository (created exclusively, mode 600 where supported).
/// Null when it cannot be read or created: callers then neither trust nor write caches.
List<int>? userSecret({String? dirOverride}) {
  if (dirOverride == null && _secretTried) return _secret;
  List<int>? out;
  try {
    final dir = Directory(dirOverride ?? machineCacheDir());
    if (FileSystemEntity.isLinkSync(dir.path)) return null;
    dir.createSync(recursive: true);
    final f = File(p.join(dir.path, 'state_secret'));
    if (FileSystemEntity.typeSync(f.path, followLinks: false) ==
        FileSystemEntityType.file) {
      final b = f.readAsBytesSync();
      if (b.length >= 32) out = b;
    } else if (!FileSystemEntity.isLinkSync(f.path)) {
      final r = Random.secure();
      final bytes = List<int>.generate(32, (_) => r.nextInt(256));
      try {
        f.createSync(exclusive: true);
        f.writeAsBytesSync(bytes, flush: true);
        if (!Platform.isWindows)
          Process.runSync('chmod', <String>['600', f.path]);
        out = bytes;
      } on FileSystemException {
        // lost a creation race: read what the winner wrote
        final b = f.existsSync() ? f.readAsBytesSync() : <int>[];
        if (b.length >= 32) out = b;
      }
    }
  } on Object {
    out = null;
  }
  if (dirOverride == null) {
    _secret = out;
    _secretTried = true;
  }
  return out;
}

/// Test hook: forget the memoised secret.
void resetUserSecretForTests() {
  _secret = null;
  _secretTried = false;
}

/// SHA-256 hex of [body] (plain content address).
String sha256Hex(String body) => sha256.convert(utf8.encode(body)).toString();

/// Integrity tag of a cache entry: HMAC-SHA256(user secret, [parts] joined by newlines).
/// Null when no secret is available.
String? sealBody(Iterable<String> parts, {List<int>? secret}) {
  final k = secret ?? userSecret();
  if (k == null) return null;
  return Hmac(sha256, k).convert(utf8.encode(parts.join('\n'))).toString();
}

/// True when [tag] matches [parts] (constant-time compare).
bool verifySeal(String? tag, Iterable<String> parts, {List<int>? secret}) {
  if (tag == null) return false;
  final want = sealBody(parts, secret: secret);
  if (want == null || want.length != tag.length) return false;
  var d = 0;
  for (var i = 0; i < want.length; i++) {
    d |= want.codeUnitAt(i) ^ tag.codeUnitAt(i);
  }
  return d == 0;
}

/// True when `.saropa/scan/<rel>` exists as a regular file.
bool stateFileExists(String root, String rel) {
  try {
    return FileSystemEntity.typeSync(
          statePath(root, rel),
          followLinks: false,
        ) ==
        FileSystemEntityType.file;
  } on FileSystemException {
    return false;
  }
}
