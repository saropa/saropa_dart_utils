/// State directory names (single source of truth) and the one-time migration
/// of the pre-2.4 `<root>/.saropa_scan` directory to `<root>/.saropa/scan`.
///
/// Split out of `state_dir.dart` (file-size limit); that file re-exports this
/// one, so existing imports keep working.
library;

import 'dart:io';

import 'package:path/path.dart' as p;

import 'state_move.dart';
import 'state_sweep.dart';

export 'state_move.dart';
export 'state_sweep.dart';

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

/// User-visible one-line notice (single source of truth for the wording);
/// goes to stderr so `--format json` stdout stays clean.
const String migrationNoticeText =
    'Moved scanner state: $legacyStateDirName -> $stateDirName';

/// Set when a migration actually moved something this process and not yet
/// shown. WHY a flag instead of a return value only: the first migration is
/// triggered deep inside state reads, far from the CLI that prints.
bool _noticePending = false;

/// Returns [migrationNoticeText] once after a real migration, else null.
/// Reading clears it, so repeat calls (and repeat runs, which find nothing to
/// move) print nothing.
String? takeMigrationNotice() {
  if (!_noticePending) {
    return null;
  }
  _noticePending = false;
  return migrationNoticeText;
}

/// Test hook: forget which roots were migrated so a test can re-run it.
void resetStateMigrationForTests() {
  _migratedRoots.clear();
  _noticePending = false;
}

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
/// - stale `<dest>.migrating-*` temps from a crashed copy are swept first;
/// - never throws: a failed migration just leaves the legacy dir in place.
///
/// Returns true only when this call moved at least one entry.
bool migrateLegacyState(String root) {
  try {
    final String rootAbs = p.normalize(p.absolute(root));
    if (!_migratedRoots.add(rootAbs)) {
      return false;
    }
    // Once per root, before the legacy check: a crash leftover must be
    // cleaned even when the retry already moved the legacy dir by rename.
    sweepStaleMigrationTemps(<String>[
      p.join(rootAbs, stateParentDirName),
      p.join(rootAbs, stateDirName),
    ]);
    final String old = p.join(rootAbs, legacyStateDirName);
    if (FileSystemEntity.typeSync(old, followLinks: false) !=
        FileSystemEntityType.directory) {
      return false; // absent, a link or a file: nothing safe to migrate
    }
    final String parent = p.join(rootAbs, stateParentDirName);
    final FileSystemEntityType pt = FileSystemEntity.typeSync(
      parent,
      followLinks: false,
    );
    if (pt == FileSystemEntityType.notFound) {
      Directory(parent).createSync();
    } else if (pt != FileSystemEntityType.directory) {
      return false; // `.saropa` is a symlink or file: refuse
    }
    final String fresh = p.join(rootAbs, stateDirName);
    final FileSystemEntityType nt = FileSystemEntity.typeSync(
      fresh,
      followLinks: false,
    );
    var moved = false;
    if (nt == FileSystemEntityType.notFound) {
      moved = moveEntry(old, fresh);
    } else if (nt == FileSystemEntityType.directory) {
      moved = _mergeMissing(old, fresh) > 0;
    }
    // Arm the one-time notice only for a real move (not conflicts-only).
    if (moved) {
      _noticePending = true;
    }
    return moved;
  } on Object {
    // Migration is best effort: never fail a scan because of it.
    return false;
  }
}

/// Moves each direct child of [from] that does not exist in [to]; leaves
/// conflicts and symlinks alone, then removes [from] only if it became empty.
/// Returns how many entries were moved.
int _mergeMissing(String from, String to) {
  var moved = 0;
  for (final FileSystemEntity e in Directory(from).listSync(
    followLinks: false,
  )) {
    final String dest = p.join(to, p.basename(e.path));
    if (e is Link) {
      continue; // never follow or relocate links
    }
    if (FileSystemEntity.typeSync(dest, followLinks: false) !=
        FileSystemEntityType.notFound) {
      continue; // conflict: the new location wins, legacy copy stays
    }
    if (moveEntry(e.path, dest)) {
      moved++;
    }
  }
  try {
    Directory(from).deleteSync(); // non-recursive: succeeds only when empty
  } on FileSystemException {
    // still holds conflicts / links: leave it
  }
  return moved;
}
