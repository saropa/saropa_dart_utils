/// Move primitive for the state-dir migration: rename first, atomic
/// link-skipping copy as the fallback. Split from `state_migration.dart`
/// (file-size limit); that file re-exports this one.
library;

import 'dart:io';
import 'dart:math' show Random;

import 'package:path/path.dart' as p;

import 'state_sweep.dart' show migratingTempMarker;

/// Renames [from] to [to]; falls back to a link-skipping copy followed by
/// deleting the source when the rename is not possible.
///
/// Returns true when the entry was moved, false when a concurrent migrator
/// had already created [to] (nothing moved by this call).
///
/// Public for tests only (package:meta is not a dependency, so no
/// `@visibleForTesting`): [forceCopy] skips the rename attempt, which
/// otherwise succeeds on a same-volume temp dir. Production code reaches it
/// only through [migrateLegacyState].
bool moveEntry(String from, String to, {bool forceCopy = false}) {
  final bool isDir =
      FileSystemEntity.typeSync(from, followLinks: false) ==
      FileSystemEntityType.directory;
  if (!forceCopy) {
    try {
      if (isDir) {
        Directory(from).renameSync(to);
      } else {
        File(from).renameSync(to);
      }
      return true;
    } on FileSystemException {
      // fall through to the copy fallback
    }
  }
  // Lost a race with another process that already created [to] (e.g. the
  // extension and CLI migrating at once): the winner's copy stands; copying
  // would overwrite its newer files, then delete the source.
  if (FileSystemEntity.typeSync(to, followLinks: false) !=
      FileSystemEntityType.notFound) {
    return false;
  }
  if (isDir) {
    _copyDirAtomically(from, to);
    Directory(from).deleteSync(recursive: true);
  } else {
    File(from).copySync(to);
    File(from).deleteSync();
  }
  return true;
}

/// Copies directory [from] to [to] via a temp sibling and a final rename.
///
/// WHY: copying straight into [to] and failing midway (disk full, locked file)
/// would leave a half-populated `.saropa/scan`; the next run then sees [to]
/// present and takes the merge path against a partial dir, or the scanner
/// treats the partial dir as complete state. Copying into `<to>.migrating-*`
/// means [to] only ever appears fully populated, and any failure removes the
/// temp dir so a later retry starts clean. The source is deleted by the caller
/// only after this returns, so a failure never loses legacy data.
void _copyDirAtomically(String from, String to) {
  final String tmp = '$to$migratingTempMarker${Random().nextInt(1 << 32)}';
  try {
    _copyTree(from, tmp);
    Directory(tmp).renameSync(to);
  } on Object {
    // Includes losing the final rename to a concurrent migrator (the winner's
    // dir stands) and any mid-copy failure: discard the partial temp copy.
    try {
      Directory(tmp).deleteSync(recursive: true);
    } on FileSystemException {
      // best effort: a stray temp dir is harmless, [to] is untouched
    }
    rethrow;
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
