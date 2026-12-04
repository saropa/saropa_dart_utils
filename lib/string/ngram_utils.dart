/// N-gram generator for strings — character and word n-grams (roadmap #405).
library;

import 'package:characters/characters.dart';

/// Returns character n-grams of [s] with length [n].
/// Overlapping windows; empty string or n < 1 returns empty list.
///
/// Characters are grapheme clusters, so an emoji or a letter plus combining
/// mark is one character and is never split across grams.
///
/// **Example:**
/// ```dart
/// characterNgrams('abc', 2);  // ['ab', 'bc']
/// characterNgrams('a👋b', 2); // ['a👋', '👋b']
/// ```
/// Audited: 2026-06-12 11:26 EDT
List<String> characterNgrams(String s, int n) {
  // Count and slice by grapheme. The old code sized the list from code-unit
  // `length` but sliced with grapheme-indexed substringSafe, so emoji input
  // produced extra short or empty trailing grams.
  final Characters chars = s.characters;
  if (n < 1 || chars.length < n) return <String>[];
  final int count = chars.length - n + 1;
  return List<String>.generate(count, (int i) => chars.getRange(i, i + n).string);
}

/// Returns word n-grams of [s] with [n] words per gram.
/// Words are split on whitespace; empty or n < 1 returns empty list.
/// Audited: 2026-06-12 11:26 EDT
List<List<String>> wordNgrams(String s, int n) {
  if (n < 1) return <List<String>>[];
  final List<String> words = s.trim().split(RegExp(r'\s+'));
  if (words.isEmpty || words.length < n) return <List<String>>[];
  final int count = words.length - n + 1;
  return List.generate(count, (int i) => words.sublist(i, i + n));
}
