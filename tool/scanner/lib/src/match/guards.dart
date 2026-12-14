/// Optional per-rule guards evaluated on a match's captured holes.
///
/// Catalog JSON (all keys optional, unknown keys ignored):
///
/// ```json
/// "guards": {
///   "noNullAwareInReceiver": true,        // or ["$1", "$2"]; default hole $1
///   "receiverIsPlainIdentifier": true,    // or ["$1"]: hole is one identifier
///   "holeIsSideEffectFree": ["$1"],       // no calls, ++/--, assignment, await
///   "sameTextHoles": [["$1", "$2"]]       // or ["$1","$2"]: holes textually equal
/// }
/// ```
///
/// File-level guard `"receiverNotDeclaredCollection": ["$1"]` is evaluated in
/// `matcher.dart` (it needs the whole source, see `receiver_decl.dart`);
/// [guardsPass] deliberately ignores it.
///
/// Also `"holeIsNotNullLiteral": ["$2"]`: the hole must not be the literal
/// `null` (e.g. `x.isEmpty ? null : x` is not `x.orDefault(null)`).
///
/// And `"holeHasNoAwait": ["$A"]`: the hole must not contain `await`. Use it
/// when the replacement moves the hole into a synchronous closure (e.g.
/// `map.ensureKey(k, () => $A)`), where an `await` does not compile. Unlike
/// `holeIsSideEffectFree`, calls stay allowed.
library;

final RegExp _plainIdent = RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$');
final RegExp _nullAware = RegExp(r'\?\s*(\.|\[|\.\.)');
final RegExp _callLike = RegExp(r'[A-Za-z0-9_\)\]>]\s*[\(]');
final RegExp _mutation = RegExp(r'\+\+|--|(?<![=!<>])=(?![=>])|\bawait\b|\.\.');

// `await` as a whole word (not `awaitAll` or `_await`), for holeHasNoAwait.
final RegExp _await = RegExp(r'\bawait\b');

String _key(Object? h) => h.toString().replaceFirst(r'$', '');

List<String> _holes(Object? v, {List<String> dflt = const <String>['1']}) {
  if (v is List) return <String>[for (final h in v) _key(h)];
  if (v == true) return dflt;
  return const <String>[];
}

String _squash(String s) => s.replaceAll(RegExp(r'\s+'), '');

/// True when every guard in [guards] accepts [caps] (hole name -> source text).
bool guardsPass(Map<String, dynamic> guards, Map<String, String> caps) {
  // `receiverNotDeclaredCollection` is a known key but a no-op here: it needs
  // the whole file source, so the matcher token loop enforces it instead
  // (see `_receiverIsDeclaredCollection` in matcher.dart).
  for (final h in _holes(guards['noNullAwareInReceiver'])) {
    final t = caps[h];
    if (t != null && _nullAware.hasMatch(t)) return false;
  }
  for (final h in _holes(guards['receiverIsPlainIdentifier'])) {
    final t = caps[h];
    if (t == null || !_plainIdent.hasMatch(t.trim())) return false;
  }
  for (final h in _holes(
    guards['holeIsSideEffectFree'],
    dflt: const <String>[],
  )) {
    final t = caps[h];
    if (t == null) continue;
    if (_callLike.hasMatch(t) || _mutation.hasMatch(t)) return false;
  }
  for (final h in _holes(guards['holeHasNoAwait'], dflt: const <String>[])) {
    // A rewrite that wraps the hole in a sync closure cannot keep an await:
    // veto the whole finding so no message suggests an uncompilable rewrite.
    if (_await.hasMatch(caps[h] ?? '')) return false;
  }
  for (final h in _holes(
    guards['holeIsNotNullLiteral'],
    dflt: const <String>[],
  )) {
    if (caps[h]?.trim() == 'null') return false;
  }
  final same = guards['sameTextHoles'];
  if (same is List && same.isNotEmpty) {
    final groups =
        same.first is List ? same.cast<List<dynamic>>() : <List<dynamic>>[same];
    for (final g in groups) {
      final texts = <String>{
        for (final h in g) _squash(caps[_key(h)] ?? '\u0000${_key(h)}'),
      };
      if (texts.length > 1) return false;
    }
  }
  return true;
}

/// True when [text] contains a call, mutation or `await`: evaluating it twice is not the same as once.
bool mayHaveSideEffects(String text) =>
    _callLike.hasMatch(text) || _mutation.hasMatch(text);

/// Holes (`$1`..`$9`) that [pattern] uses more than once, as keys of the capture map.
Set<String> repeatedHoles(String pattern) {
  final seen = <String>{};
  final out = <String>{};
  for (final m in RegExp(r'\$([1-9A-F])').allMatches(pattern)) {
    if (!seen.add(m.group(1)!)) out.add(m.group(1)!);
  }
  return out;
}
