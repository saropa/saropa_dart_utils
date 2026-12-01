/// Import insertion using the analyzer's parser (no resolution).
library;

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';

/// The package barrel that re-exports everything.
const String kBarrelUri = 'package:saropa_dart_utils/saropa_dart_utils.dart';

/// Result of [ensureImport].
class ImportOutcome {
  const ImportOutcome.unchanged(this.text) : blocked = null;
  const ImportOutcome.changed(this.text) : blocked = null;
  const ImportOutcome.blocked(this.blocked) : text = null;

  /// New text, or null when [blocked].
  final String? text;

  /// Reason the import cannot be added safely.
  final String? blocked;
}

int _group(String uri) {
  if (uri.startsWith('dart:')) return 0;
  if (uri.startsWith('package:')) return 1;
  return 2;
}

int _cmp(String a, String b) {
  final int g = _group(a).compareTo(_group(b));
  return g != 0 ? g : a.compareTo(b);
}

bool _plain(ImportDirective d) =>
    d.prefix == null && d.deferredKeyword == null && d.configurations.isEmpty;

/// Top-level names declared in [unit].
Set<String> declaredNames(CompilationUnit unit) {
  final Set<String> names = <String>{};
  for (final CompilationUnitMember m in unit.declarations) {
    if (m is NamedCompilationUnitMember) {
      names.add(m.name.toString());
    } else if (m is TopLevelVariableDeclaration) {
      for (final VariableDeclaration v in m.variables.variables) {
        names.add(v.name.toString());
      }
    }
  }
  return names;
}

/// Ensures [text] imports [uri] (unprefixed). Never removes an import.
///
/// * Already imported directly (plain) or via the barrel -> unchanged.
/// * A direct import with `show` is extended / `hide` is trimmed when
///   [symbols] are known; if they are unknown the import is [blocked].
/// * Prefixed (`as x`) / deferred / conditional imports do not satisfy an
///   unprefixed use, so a separate plain import is added.
/// * A local declaration or another import's `show` that already uses one of
///   [symbols] makes the add [blocked] (name clash).
ImportOutcome ensureImport(
  String text,
  String uri,
  String eol, {
  List<String> symbols = const <String>[],
}) {
  final CompilationUnit unit = parseString(
    content: text,
    throwIfDiagnostics: false,
  ).unit;
  final List<ImportDirective> imports = unit.directives
      .whereType<ImportDirective>()
      .toList();

  // 1. satisfied / extendable existing imports.
  for (final ImportDirective d in imports) {
    if (!_plain(d)) continue;
    final String? u = d.uri.stringValue;
    final bool direct = u == uri;
    final bool barrel = u == kBarrelUri && uri != kBarrelUri;
    if (!direct && !barrel) continue;
    if (d.combinators.isEmpty) return ImportOutcome.unchanged(text);

    final bool exposes = _exposes(d, symbols);
    if (symbols.isNotEmpty && exposes) return ImportOutcome.unchanged(text);
    if (barrel) continue; // fall through: add a direct import instead.
    if (symbols.isEmpty) {
      return ImportOutcome.blocked(
        'existing import of $uri has show/hide and the needed symbols are unknown',
      );
    }
    return ImportOutcome.changed(_rewriteCombinators(text, d, symbols));
  }

  // 2. clash checks before adding a new import.
  if (symbols.isNotEmpty) {
    final Set<String> local = declaredNames(unit);
    for (final String s in symbols) {
      if (local.contains(s)) {
        return ImportOutcome.blocked(
          'name clash: "$s" is declared in this library',
        );
      }
    }
    for (final ImportDirective d in imports) {
      if (!_plain(d) || d.uri.stringValue == uri) continue;
      for (final Combinator c in d.combinators) {
        if (c is ShowCombinator) {
          for (final SimpleIdentifier n in c.shownNames) {
            if (symbols.contains(n.toString())) {
              return ImportOutcome.blocked(
                'name clash: "$n" already imported from ${d.uri.stringValue}',
              );
            }
          }
        }
      }
    }
  }

  return ImportOutcome.changed(_insert(text, unit, imports, uri, eol));
}

bool _exposes(ImportDirective d, List<String> symbols) {
  if (symbols.isEmpty) return false;
  for (final Combinator c in d.combinators) {
    if (c is ShowCombinator) {
      final Set<String> shown = c.shownNames
          .map((SimpleIdentifier n) => n.toString())
          .toSet();
      if (!symbols.every(shown.contains)) return false;
    } else if (c is HideCombinator) {
      final Set<String> hidden = c.hiddenNames
          .map((SimpleIdentifier n) => n.toString())
          .toSet();
      if (symbols.any(hidden.contains)) return false;
    }
  }
  return true;
}

String _rewriteCombinators(
  String text,
  ImportDirective d,
  List<String> symbols,
) {
  final List<String> parts = <String>[];
  for (final Combinator c in d.combinators) {
    if (c is ShowCombinator) {
      final List<String> names = c.shownNames
          .map((SimpleIdentifier n) => n.toString())
          .toList();
      for (final String s in symbols) {
        if (!names.contains(s)) names.add(s);
      }
      names.sort();
      parts.add('show ${names.join(', ')}');
    } else if (c is HideCombinator) {
      final List<String> names = c.hiddenNames
          .map((SimpleIdentifier n) => n.toString())
          .where((String n) => !symbols.contains(n))
          .toList();
      if (names.isNotEmpty) parts.add('hide ${names.join(', ')}');
    }
  }
  final int start = d.combinators.first.offset;
  final int end = d.combinators.last.end;
  if (parts.isEmpty) {
    // Drop the now-empty combinator list including the space before it.
    int s = start;
    while (s > 0 && text[s - 1] == ' ') {
      s--;
    }
    return text.replaceRange(s, end, '');
  }
  return text.replaceRange(start, end, parts.join(' '));
}

/// Offset where the comment chain attached to [tok] (contiguous, no blank
/// line) begins, else the token's own offset.
int _attachedStart(String text, Token tok) {
  final List<Token> comments = <Token>[];
  for (Token? c = tok.precedingComments; c != null; c = c.next) {
    comments.add(c);
  }
  int start = tok.offset;
  for (int i = comments.length - 1; i >= 0; i--) {
    final String gap = text.substring(comments[i].end, start);
    final int breaks = RegExp(r'\r\n|\n|\r').allMatches(gap).length;
    if (breaks > 1) break;
    start = comments[i].offset;
  }
  return start;
}

int _lineStart(String text, int off) {
  int i = off;
  while (i > 0 && text[i - 1] != '\n' && text[i - 1] != '\r') {
    i--;
  }
  return i;
}

int _afterLine(String text, int off) {
  int i = off;
  while (i < text.length && text[i] != '\n' && text[i] != '\r') {
    i++;
  }
  if (i < text.length) {
    if (text[i] == '\r' && i + 1 < text.length && text[i + 1] == '\n') {
      i++;
    }
    i++;
  }
  return i;
}

bool _nextLineBlank(String text, int off) {
  if (off >= text.length) return true;
  final int e = _afterLine(text, off);
  return text.substring(off, e).trim().isEmpty;
}

String _insert(
  String text,
  CompilationUnit unit,
  List<ImportDirective> imports,
  String uri,
  String eol,
) {
  String quote = "'";
  if (imports.isNotEmpty &&
      imports.every((ImportDirective d) => d.uri.toSource().startsWith('"'))) {
    quote = '"';
  }
  final String line = 'import $quote$uri$quote;';
  final int g = _group(uri);

  if (imports.isNotEmpty) {
    int? j;
    for (int i = 0; i < imports.length; i++) {
      if (_cmp(uri, imports[i].uri.stringValue ?? '') < 0) {
        j = i;
        break;
      }
    }
    if (j != null) {
      final int at = _lineStart(
        text,
        _attachedStart(text, imports[j].beginToken),
      );
      final bool gap = _group(imports[j].uri.stringValue ?? '') != g;
      return text.replaceRange(at, at, '$line$eol${gap ? eol : ''}');
    }
    final ImportDirective last = imports.last;
    int at = _afterLine(text, last.end);
    final bool noEol = at > 0 && text[at - 1] != '\n' && text[at - 1] != '\r';
    final bool gap = _group(last.uri.stringValue ?? '') != g;
    return text.replaceRange(
      at,
      at,
      '${noEol ? eol : ''}${gap ? eol : ''}$line$eol',
    );
  }

  // No imports yet.
  final LibraryDirective? lib = unit.directives
      .whereType<LibraryDirective>()
      .firstOrNull;
  if (lib != null) {
    final int at = _afterLine(text, lib.end);
    final bool noEol = at > 0 && text[at - 1] != '\n' && text[at - 1] != '\r';
    final bool needBlankAfter = !_nextLineBlank(text, at);
    return text.replaceRange(
      at,
      at,
      '${noEol ? eol : ''}$eol$line$eol${needBlankAfter ? eol : ''}',
    );
  }
  final Token? first = unit.directives.isNotEmpty
      ? unit.directives.first.beginToken
      : (unit.declarations.isNotEmpty
            ? unit.declarations.first.beginToken
            : null);
  if (first == null) return '$text$line$eol';
  final int at = _lineStart(text, _attachedStart(text, first));
  return text.replaceRange(at, at, '$line$eol$eol');
}

/// Library reference of a `part of` file, or null if [text] is not a part.
/// Returns either a relative uri (`uri`) or a library name (`name`).
({String? uri, String? name})? partOf(String text) {
  final CompilationUnit unit = parseString(
    content: text,
    throwIfDiagnostics: false,
  ).unit;
  for (final Directive d in unit.directives) {
    if (d is PartOfDirective) {
      return (uri: d.uri?.stringValue, name: d.libraryName?.toString());
    }
  }
  return null;
}

/// Declared library name (`library foo;`) or null.
String? libraryName(String text) {
  final CompilationUnit unit = parseString(
    content: text,
    throwIfDiagnostics: false,
  ).unit;
  for (final Directive d in unit.directives) {
    if (d is LibraryDirective) return d.name2?.toString();
  }
  return null;
}
