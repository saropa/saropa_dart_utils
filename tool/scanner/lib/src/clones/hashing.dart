/// Fingerprinting: exact SHA-1, structural SHA-1 and winnowing.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'block_normalizer.dart';

/// Canonical token strings for `[start, end)` with locals renumbered `$0..`
/// by first use inside the slice. [struct] selects the abstracted form.
List<String> sliceTokens(
  List<NormToken> toks,
  int start,
  int end, {
  required bool struct,
}) {
  final map = <String, int>{};
  final out = <String>[];
  for (var i = start; i < end; i++) {
    final t = toks[i];
    if (t.local != null) {
      final idx = map.putIfAbsent(t.local!, () => map.length);
      out.add('\$$idx');
    } else {
      out.add(struct ? t.struct : t.exact);
    }
  }
  return out;
}

String sha1Of(List<String> tokens) =>
    sha1.convert(utf8.encode(tokens.join('\u0001'))).toString();

/// Exact and structural hashes of a slice.
({String exact, String struct}) hashSlice(
  List<NormToken> toks,
  int start,
  int end,
) {
  return (
    exact: sha1Of(sliceTokens(toks, start, end, struct: false)),
    struct: sha1Of(sliceTokens(toks, start, end, struct: true)),
  );
}

int _fnv(String s) {
  var h = 0x811c9dc5;
  for (var i = 0; i < s.length; i++) {
    h ^= s.codeUnitAt(i);
    h = (h * 0x01000193) & 0xffffffff;
  }
  return h;
}

/// Winnowing fingerprints (Schleimer et al.) over [tokens] with k-gram length
/// [k] and window [w]. Returns the selected k-gram hashes.
Set<int> winnow(List<String> tokens, {int k = 12, int w = 8}) =>
    _winnowHashes(tokens.map(_fnv).toList(growable: false), k, w);

/// [winnow] over integer token codes (see `similarity/abstraction.dart`).
Set<int> winnowCodes(Int32List codes, {int k = 12, int w = 8}) =>
    _winnowHashes(codes, k, w);

Set<int> _winnowHashes(List<int> th, int k, int w) {
  final out = <int>{};
  if (th.length < k) return out;
  final grams = <int>[];
  for (var i = 0; i + k <= th.length; i++) {
    var h = 17;
    for (var j = 0; j < k; j++) {
      h = (h * 31 + th[i + j]) & 0x3fffffffffff;
    }
    grams.add(h);
  }
  if (grams.length <= w) {
    var m = grams[0];
    for (final g in grams) {
      if (g < m) m = g;
    }
    out.add(m);
    return out;
  }
  var lastPos = -1;
  for (var i = 0; i + w <= grams.length; i++) {
    var minPos = i;
    for (var j = i + 1; j < i + w; j++) {
      if (grams[j] <= grams[minPos]) minPos = j; // rightmost minimum
    }
    if (minPos != lastPos) {
      out.add(grams[minPos]);
      lastPos = minPos;
    }
  }
  return out;
}
