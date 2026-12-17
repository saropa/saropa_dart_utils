/// State directory names (single source of truth) and the one-time migration
/// of the pre-2.4 `<root>/.saropa_scan` directory to `<root>/.saropa/scan`.
///
/// Split out of `state_dir.dart` (file-size limit); that file re-exports this
/// one, so existing imports keep working.
library;

import 'dart:io';
import 'dart:math' show Random;

import 'package:path/path.dart' as p;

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
/// `statePath` runs on every state read and write.
final Set<String> _migratedRoots = <String>{};

/// Test hook: forget which roots were migrated so a test can re-run it.
void resetStateMigrationForTests() => _migratedRoots.clear();

/// Moves `<root>/.saropa_scan` to `<root>/.saropa/scan` once per root.
///
/// Rules (WHY: the scanner relocated its state dir; users must not lose
/// caches/history, and a hostile repo must not steer the move):
/// - the legacy entry must be a REAL directory; a symlink/junction/file is
///   ignored (never followed), matching the `safeProjectPath` refusal rules;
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
      moveEntry(old, fresh);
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
    moveEntry(e.path, dest);
  }
  try {
    Directory(from).deleteSync(); // non-recursive: succeeds only when empty
  } on FileSystemException {
    // still holds conflicts / links: leave it
  }
}

/// Renames [from] to [to]; falls back to a link-skipping copy followed by
/// deleting the source when the rename is not possible.
///
/// Public only so tests can reach the fallback: [forceCopy] skips the rename
/// attempt, which otherwise succeeds on a same-volume temp dir.
void moveEntry(String from, String to, {bool forceCopy = false}) {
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
      return;
    } on FileSystemException {
      // fall through to the copy fallback
    }
  }
  // Lost a race with another process that already created [to] (e.g. the
  // extension and CLI migrating at once): the winner's copy stands; copying
  // would overwrite its newer files, then delete the source.
  if (FileSystemEntity.typeSync(to, followLinks: false) !=
      FileSystemEntityType.notFound) {
    return;
  }
  if (isDir) {
    _copyDirAtomically(from, to);
    Directory(from).deleteSync(recursive: true);
  } else {
    File(from).copySync(to);
    File(from).deleteSync();
  }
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
  final String tmp = '$to.migrating-${Random().nextInt(1 << 32)}';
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
