/// Token abstraction levels used for seeding and verification.
library;

import 'dart:typed_data';

import '../block_normalizer.dart';

int _fnv(String s) {
  var h = 0x811c9dc5;
  for (var i = 0; i < s.length; i++) {
    h ^= s.codeUnitAt(i);
    h = (h * 0x01000193) & 0xffffffff;
  }
  return h;
}

final Set<int> _separators = <int>{_fnv(';'), _fnv('{'), _fnv('}')};

/// One hash per statement-like segment (ending at `;`, `{` or `}`) of
/// [codes] `[a, b)`. Comparing these sequences tells apart "a few tokens
/// changed" from "same small vocabulary, different statements".
Int32List segmentHashes(Int32List codes, int a, int b) {
  final out = <int>[];
  var h = 7;
  var any = false;
  for (var i = a; i < b; i++) {
    h = ((h ^ codes[i]) * 0x01000193) & 0x3fffffff;
    any = true;
    if (_separators.contains(codes[i])) {
      out.add(h);
      h = 7;
      any = false;
    }
  }
  if (any) out.add(h);
  return Int32List.fromList(out);
}

/// Maps normalized tokens to integer codes at an abstraction level.
///
/// level 1: locals alpha-renamed per slice, free identifiers and (optionally)
///          literals exact. level 2: locals and free identifiers collapsed,
///          literals collapsed by kind. level 3: level 2 plus every
///          identifier name collapsed.
class Abstraction {
  const Abstraction({
    this.level = 2,
    this.ignoreLiterals = true,
    this.ignoreIdentifiers = false,
  });

  final int level;
  final bool ignoreLiterals;
  final bool ignoreIdentifiers;

  int get _lvl => ignoreIdentifiers ? 3 : level;

  /// True when codes depend only on the token (levels 2 and 3).
  bool get stateless => _lvl >= 2;

  /// Seed codes are never stricter than level 2.
  Abstraction get seed =>
      stateless ? this : Abstraction(level: 2, ignoreLiterals: ignoreLiterals);

  String get tag => '$_lvl${ignoreLiterals ? 'l' : ''}';

  static final int _idCode = _fnv('<id>');

  int tokenCode(NormToken t) {
    if (t.local != null) return _idCode;
    if (t.litKind != null) return _fnv(ignoreLiterals ? t.struct : t.exact);
    if (t.isFree) return _idCode;
    if (_lvl >= 3 && t.exact.startsWith('id:')) return _idCode;
    return _fnv(t.exact);
  }

  /// Codes for tokens `[start, end)`.
  Int32List slice(List<NormToken> toks, int start, int end) {
    final out = Int32List(end > start ? end - start : 0);
    if (stateless) {
      for (var i = start; i < end; i++) {
        out[i - start] = tokenCode(toks[i]);
      }
      return out;
    }
    final names = <String, int>{};
    for (var i = start; i < end; i++) {
      final t = toks[i];
      if (t.local != null) {
        final idx = names.putIfAbsent(t.local!, () => names.length);
        out[i - start] = _fnv('\$$idx');
      } else if (t.litKind != null && ignoreLiterals) {
        out[i - start] = _fnv(t.struct);
      } else {
        out[i - start] = _fnv(t.exact);
      }
    }
    return out;
  }

  /// Codes of a whole token list (stateless levels only).
  Int32List all(List<NormToken> toks) => slice(toks, 0, toks.length);
}

/// Cheap lexical class of a normalized token, for explanations.
String tokenClass(NormToken t) {
  if (t.litKind != null) return 'literal';
  if (t.local != null || t.exact.startsWith('id:') || t.isFree) {
    return 'identifier';
  }
  return 'syntax';
}
