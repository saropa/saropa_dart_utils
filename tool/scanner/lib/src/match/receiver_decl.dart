/// Same-file declaration check used by the `receiverNotDeclaredCollection`
/// catalog guard.
///
/// The token matcher cannot see types, so `$2.any(($3) => $1.contains($3))`
/// also matches when `$1` is a `Set` or `List` (exact membership) rather than
/// a `String` (substring search). Rewriting that to a String extension would
/// not compile and would change the meaning. When `--resolve` is off, the
/// cheapest sound signal is the receiver's own declaration in the same file:
/// if the bare identifier is declared as a collection type or initialised with
/// a collection literal, the receiver is not a String.
library;

/// Collection type names whose `contains` is membership, not substring.
const String _collectionTypes =
    r'(?:Set|List|Iterable|Queue|LinkedHashSet|HashSet|UnmodifiableListView)';

/// True when [name] is a plain identifier that [source] declares as a
/// collection (typed or literal) and never declares as a `String`.
///
/// A String declaration of the same name anywhere in the file wins: the same
/// identifier may be reused in another scope, and a missed suppression is a
/// harmless review-level finding while a wrong suppression hides a real one.
bool isDeclaredCollection(String source, String name) {
  final id = name.trim();
  if (!RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$').hasMatch(id)) return false;
  final q = RegExp.escape(id);
  if (_declares(source, r'String\??', q)) return false;
  return _declares(source, _collectionTypes + r'\s*<[^;=(){}]*>\??', q) ||
      _hasCollectionLiteralInit(source, q);
}

/// True when [source] declares [quotedName] with the type pattern [type]
/// (parameter, field, local or top-level; an optional `get` is allowed).
bool _declares(String source, String type, String quotedName) {
  // The lookbehind rejects a collection nested in another generic (for
  // example `Map<String, List<String>> name`), whose receiver is a Map.
  return RegExp(
    '(?<![\\w\$<,.]\\s*)$type\\s+(?:get\\s+)?$quotedName\\b',
  ).hasMatch(source);
}

/// True when [quotedName] is initialised with a `[...]` or `{...}` literal,
/// optionally const and with explicit type arguments (`var w = <String>{};`).
bool _hasCollectionLiteralInit(String source, String quotedName) {
  return RegExp(
    '\\b$quotedName\\s*=\\s*(?:const\\s+)?(?:<[^;=]*?>\\s*)?[\\[{]',
  ).hasMatch(source);
}
