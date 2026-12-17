/// Sweeper for `<dest>.migrating-<n>` temp directories that a crashed or
/// killed copy-fallback migration left behind (see `_copyDirAtomically` in
/// `state_migration.dart`).
///
/// WHY: the copy fallback writes to a temp sibling and renames it into place;
/// a process killed mid-copy never reaches its own cleanup, so the temp dir
/// would sit in `.saropa/` forever. Removing it is safe only once it is old
/// enough that no live migration in another process (extension + CLI at once)
/// can still be filling it, hence the age threshold.
library;

import 'dart:io';

import 'package:path/path.dart' as p;

/// Temp-sibling marker; `state_migration.dart` builds names from this too so
/// writer and sweeper can never drift apart (single source of truth).
const String migratingTempMarker = '.migrating-';

/// A temp dir untouched for this long cannot belong to a live migration.
const Duration staleMigrationTempAge = Duration(hours: 1);

/// Matches `<name>.migrating-<digits>` exactly, so unrelated entries that
/// merely contain the marker are never deleted.
final RegExp _tempName = RegExp(r'^.+\.migrating-\d+$');

/// Deletes stale `*.migrating-<n>` real directories directly inside each of
/// [dirs]. [now] is injectable so tests can age a fresh dir without touching
/// mtimes (directory mtimes cannot be set from Dart).
///
/// Never follows links (links are skipped, not even deleted), and never
/// throws: a sweep failure must not fail a scan.
void sweepStaleMigrationTemps(
  Iterable<String> dirs, {
  Duration maxAge = staleMigrationTempAge,
  DateTime? now,
}) {
  final DateTime clock = now ?? DateTime.now();
  for (final String dir in dirs) {
    try {
      _sweepOne(dir, maxAge, clock);
    } on Object {
      // best effort: an unreadable dir is simply left alone
    }
  }
}

/// Sweeps one directory; a per-entry failure skips only that entry.
void _sweepOne(String dir, Duration maxAge, DateTime clock) {
  // A symlinked or missing parent is not ours to list.
  if (FileSystemEntity.typeSync(dir, followLinks: false) !=
      FileSystemEntityType.directory) {
    return;
  }
  for (final FileSystemEntity e in Directory(dir).listSync(
    followLinks: false,
  )) {
    // Real directories only: `is Directory` is false for links with
    // followLinks off, and a hostile link named like a temp must not be hit.
    if (e is! Directory || !_tempName.hasMatch(p.basename(e.path))) {
      continue;
    }
    try {
      if (clock.difference(e.statSync().modified) >= maxAge) {
        e.deleteSync(recursive: true);
      }
    } on FileSystemException {
      // locked or vanished (another sweeper won): skip
    }
  }
}
