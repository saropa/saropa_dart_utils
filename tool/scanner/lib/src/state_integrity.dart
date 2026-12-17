/// Cache integrity helpers split out of `state_dir.dart` (file-size limit).
///
/// [sealBody] / [verifySeal] tag cache entries with an HMAC-SHA256 keyed by a
/// per-user secret that lives OUTSIDE the repository (user cache dir), so a
/// cache committed to a hostile repo cannot carry valid tags. `state_dir.dart`
/// re-exports this file, so existing imports keep working.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math' show Random;

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'governor/platform.dart' show machineCacheDir;

List<int>? _secret;
bool _secretTried = false;

/// Per-user secret outside any repository (created exclusively, mode 600 where supported).
/// Null when it cannot be read or created: callers then neither trust nor write caches.
List<int>? userSecret({String? dirOverride}) {
  if (dirOverride == null && _secretTried) {
    return _secret;
  }
  List<int>? out;
  try {
    final dir = Directory(dirOverride ?? machineCacheDir());
    if (FileSystemEntity.isLinkSync(dir.path)) {
      return null;
    }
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
        if (!Platform.isWindows) {
          Process.runSync('chmod', <String>['600', f.path]);
        }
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
  if (k == null) {
    return null;
  }
  return Hmac(sha256, k).convert(utf8.encode(parts.join('\n'))).toString();
}

/// True when [tag] matches [parts] (constant-time compare).
bool verifySeal(String? tag, Iterable<String> parts, {List<int>? secret}) {
  if (tag == null) {
    return false;
  }
  final want = sealBody(parts, secret: secret);
  if (want == null || want.length != tag.length) {
    return false;
  }
  var d = 0;
  for (var i = 0; i < want.length; i++) {
    d |= want.codeUnitAt(i) ^ tag.codeUnitAt(i);
  }
  return d == 0;
}
