/// Fingerprints over canonical token streams: exact, structural, winnowing.
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../normalize/normalize.dart';

/// SHA-1 hex of tokens `[from, to)` using exact token text.
String exactHash(List<CanonToken> tokens, [int from = 0, int? to]) =>
    _sha1(tokens, from, to, (t) => t.hashText);

/// SHA-1 hex of tokens `[from, to)` with every literal abstracted.
String structHash(List<CanonToken> tokens, [int from = 0, int? to]) =>
    _sha1(tokens, from, to, (t) => t.abstractText);

String _sha1(
  List<CanonToken> tokens,
  int from,
  int? to,
  String Function(CanonToken) pick,
) {
  // Clamp: out-of-range bounds hash what exists instead of throwing.
  final end = (to ?? tokens.length).clamp(0, tokens.length);
  from = from.clamp(0, end);
  final sb = StringBuffer();
  for (var i = from; i < end; i++) {
    if (i > from) sb.write(' ');
    sb.write(pick(tokens[i]));
  }
  return sha1.convert(utf8.encode(sb.toString())).toString();
}

/// One winnowing fingerprint: k-gram hash and the token index it starts at.
class WinnowFingerprint {
  const WinnowFingerprint(this.hash, this.position);
  final int hash;
  final int position;
}

int _fnv(String s) {
  var h = 0x811c9dc5;
  for (var i = 0; i < s.length; i++) {
    h ^= s.codeUnitAt(i);
    h = (h * 0x01000193) & 0xffffffff;
  }
  return h;
}

/// Winnowing (Schleimer et al.) over struct tokens: k-gram size [k], window
/// [w]. Returns the minimum hash of each window (rightmost on ties), with
/// consecutive duplicates of the same position removed.
List<WinnowFingerprint> winnow(
  List<CanonToken> tokens, {
  int k = 12,
  int w = 8,
}) {
  if (k < 1) k = 1;
  if (w < 1) w = 1;
  if (tokens.length < k) return const <WinnowFingerprint>[];
  final tokenHashes = [for (final t in tokens) _fnv(t.abstractText)];
  final grams = <int>[];
  for (var i = 0; i + k <= tokens.length; i++) {
    var h = 0;
    for (var j = 0; j < k; j++) {
      h = (h * 31 + tokenHashes[i + j]) & 0x7fffffff;
    }
    grams.add(h);
  }
  final out = <WinnowFingerprint>[];
  var lastPos = -1;
  final win = w > grams.length ? grams.length : w;
  for (var i = 0; i + win <= grams.length; i++) {
    var minIdx = i;
    for (var j = i; j < i + win; j++) {
      if (grams[j] <= grams[minIdx]) minIdx = j;
    }
    if (minIdx != lastPos) {
      out.add(WinnowFingerprint(grams[minIdx], minIdx));
      lastPos = minIdx;
    }
  }
  return out;
}

/// Jaccard similarity of two fingerprint sets (by hash).
double winnowSimilarity(List<WinnowFingerprint> a, List<WinnowFingerprint> b) {
  if (a.isEmpty || b.isEmpty) return 0;
  final sa = a.map((e) => e.hash).toSet();
  final sb = b.map((e) => e.hash).toSet();
  final inter = sa.intersection(sb).length;
  final union = sa.length + sb.length - inter;
  return union == 0 ? 0 : inter / union;
}

/// SHA-1 hex of arbitrary text (used for regex-matched snippets).
String exactHashOfText(String text) =>
    sha1.convert(utf8.encode(text)).toString();
