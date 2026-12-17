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
/// The directory-name constants and the legacy `.saropa_scan` migration live in
/// `state_migration.dart`, the HMAC cache seal in `state_integrity.dart`; both
/// are re-exported here so every existing `state_dir.dart` import keeps working.
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'fix/journal.dart'
    show UnsafePathException, atomicWrite, safeProjectPath;
import 'state_migration.dart';

export 'state_integrity.dart';
export 'state_migration.dart';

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
        FileSystemEntityType.file) {
      return null;
    }
    final f = File(path);
    if (f.lengthSync() > maxBytes) {
      return null;
    }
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
  if (b == null) {
    return null;
  }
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
    if (ensureStateDir(root, dir) == null) {
      return false;
    }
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
    if (ensureStateDir(root, dir) == null) {
      return false;
    }
    final path = statePath(root, rel);
    final t = FileSystemEntity.typeSync(path, followLinks: false);
    if (t != FileSystemEntityType.file && t != FileSystemEntityType.notFound) {
      return false;
    }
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
        FileSystemEntityType.directory) {
      return;
    }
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
