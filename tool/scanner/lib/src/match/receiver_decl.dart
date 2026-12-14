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
///
/// Known limit: only a bare identifier is checked. The matcher captures
/// `this.words` as `words` (so it is checked), but `obj.words` is never
/// vetoed and stays reported.
library;

import 'lexer.dart' show blankCommentsAndStrings;

/// Collection type names whose `contains` is membership, not substring.
const String _collectionTypes =
    r'(?:Set|List|Iterable|Queue|LinkedHashSet|HashSet|UnmodifiableListView)';

/// Start of a collection literal (`[`, `{`, `<T>{`, `const <T>[`).
const String _literalStart = r'(?:const\s+)?(?:<[^;=]*?>\s*)?[\[{]';

/// Matches a collection type name followed by its opening `<`.
final RegExp _collectionOpen = RegExp('(?<![\\w\$])$_collectionTypes\\s*<');

/// Single-entry cache for [_codeOnly]: the matcher calls
/// [isDeclaredCollection] once per candidate match against the same file
/// text, and re-lexing the whole file for each match would be O(n) per match.
String? _cachedRaw;
String _cachedCode = '';

/// [source] with comments and string literals blanked, lexed once per source.
///
/// Compared by identity: the matcher passes the same string instance for every
/// match in a file, and `==` on a large string would itself cost O(n).
/// `CatalogMatcher` receives one source string per file and hands that same
/// instance to every match, so a single entry is enough; the next file's
/// different instance replaces it. The entry only keeps the last scanned file
/// alive (bounded by one file), so no explicit clear is needed.
String _codeOnly(String source) {
  if (!identical(source, _cachedRaw)) {
    _cachedCode = blankCommentsAndStrings(source);
    _cachedRaw = source;
  }
  return _cachedCode;
}

/// True when [name] is a plain identifier that [source] declares as a
/// collection (typed or literal) and never declares as a non-collection.
///
/// Any same-name declaration that is a String, `dynamic`, or `var`/`final`
/// with a non-literal initialiser, or an untyped closure parameter, cancels
/// the veto: the identifier may be reused in another scope, and a missed
/// suppression is a harmless review-level finding while a wrong suppression
/// hides a real one.
bool isDeclaredCollection(String rawSource, String name) {
  final id = name.trim();
  if (!RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$').hasMatch(id)) return false;
  // Declarations are found by regex, so comments and string literals must be
  // blanked first or `// Set<String> x;` / `'Set<String> x'` fake a
  // declaration and hide a real String-receiver finding.
  final source = _codeOnly(rawSource);
  final q = RegExp.escape(id);
  if (_declaresNonCollection(source, q)) return false;
  return _declaresCollectionType(source, q) ||
      _hasCollectionLiteralInit(source, q);
}

/// True when [source] declares [q] (a regex-escaped name) as something that
/// proves it is not (always) a collection: String, `dynamic`, a `var`/`final`
/// initialised with a non-literal, or an untyped closure/function parameter.
bool _declaresNonCollection(String source, String q) {
  // String / String? / dynamic typed declaration (param, field, local, getter).
  final typed =
      RegExp('(?<![\\w\$])(?:String\\??|dynamic)\\s+(?:get\\s+)?$q\\b');
  // `final text = p.name;` : initialiser is not a collection literal. The
  // lookahead sits right after `=` and absorbs its own whitespace; placing it
  // after a `\s*` would let backtracking skip the literal check.
  final inferred = RegExp(
    '\\b(?:var|final|const|late)\\s+$q\\s*=(?!\\s*$_literalStart)',
  );
  // `(name) =>`, `(a, name) {`: untyped parameter whose type is unknown.
  final untyped = RegExp(
    '\\(\\s*(?:[^()]*,\\s*)?$q\\s*(?:,[^()]*)?\\)\\s*(?:async\\s*)?(?:=>|\\{)',
  );
  return typed.hasMatch(source) ||
      inferred.hasMatch(source) ||
      untyped.hasMatch(source);
}

/// True when [source] declares [q] with a collection type, including nested
/// and record type arguments (`Set<(String, int)>`, `Set<Foo<Bar, Baz>>`).
///
/// Type arguments are balanced by a manual scan because a regex cannot match
/// nested `<>`; a collection nested inside another generic is ignored.
bool _declaresCollectionType(String source, String q) {
  final after = RegExp('\\??\\s+(?:get\\s+)?$q\\b');
  for (final m in _collectionOpen.allMatches(source)) {
    if (_isNestedInGenerics(source, m.start)) continue;
    final end = _closeOfGeneric(source, m.end);
    if (end != null && after.matchAsPrefix(source, end) != null) return true;
  }
  return false;
}

/// Index just past the `>` that closes the generic opened before [from], or
/// null when unbalanced before a statement end.
int? _closeOfGeneric(String source, int from) {
  var depth = 1;
  for (var i = from; i < source.length; i++) {
    final c = source[i];
    if (c == ';') return null;
    if (c == '<') depth++;
    // `=>` is an arrow inside a function type, not a closing bracket.
    if (c == '>' && (i == 0 || source[i - 1] != '=')) depth--;
    if (depth == 0) return i + 1;
  }
  return null;
}

/// True when the type starting at [start] sits inside another generic's
/// argument list (`Map<String, List<String>> name` is a Map, not a List).
///
/// Scans backwards for an unmatched `<`; a `(`, `;`, `{`, `}` or `)` ends the
/// statement or parameter list first, so ordinary `, List<T> p` parameters
/// are not mistaken for generic arguments.
bool _isNestedInGenerics(String source, int start) {
  var closed = 0;
  for (var i = start - 1; i >= 0; i--) {
    final c = source[i];
    if (c == '>' && (i == 0 || source[i - 1] != '=')) closed++;
    if (c == '<') {
      if (closed == 0) return true;
      closed--;
    }
    if ('(){};'.contains(c)) return false;
  }
  return false;
}

/// True when [q] is declared with `var`/`final`/`const`/`late` and a `[...]`
/// or `{...}` literal initialiser (optionally const, with type arguments).
///
/// The declaration keyword is required so a field assignment such as
/// `other.name = {...}` or a statement like `name = [1]` cannot count.
bool _hasCollectionLiteralInit(String source, String q) {
  return RegExp(
    '\\b(?:var|final|const|late)\\s+$q\\s*=\\s*$_literalStart',
  ).hasMatch(source);
}
