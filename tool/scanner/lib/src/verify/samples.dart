/// Input synthesis for catalog verification: infers a Dart type per template
/// hole from the entry's receiver type and the way the hole is used, then
/// supplies edge-case sample literals for that type.
library;

import '../catalog/catalog.dart';

/// One hole of a template, bound to a typed parameter of the harness.
class HoleSpec {
  const HoleSpec(this.key, this.type, this.literals, this.labels);

  /// Hole key: `1`..`9` or `A`..`F`.
  final String key;

  /// Dart type of the parameter.
  final String type;

  /// Dart expressions, one per sample.
  final List<String> literals;

  /// Human readable form of each sample (used in divergence reports).
  final List<String> labels;

  String get variable => 'h$key';
}

/// A synthesised verification problem for one catalog entry.
class Synthesis {
  const Synthesis({
    required this.params,
    required this.original,
    required this.replacement,
    required this.statement,
    required this.resultVariable,
  });

  final List<HoleSpec> params;

  /// Original / replacement source with holes substituted.
  final String original;
  final String replacement;

  /// True for statement templates (`if (...) x.add(y);`): the body mutates
  /// [resultVariable], which is what gets compared.
  final bool statement;
  final String? resultVariable;
}

/// Outcome of [synthesise]: either a problem or the reason it cannot be built.
class SynthesisResult {
  const SynthesisResult.ok(Synthesis this.synthesis) : unsupported = null;
  const SynthesisResult.unsupported(String this.unsupported) : synthesis = null;
  final Synthesis? synthesis;
  final String? unsupported;
}

final RegExp _holeRe = RegExp(r'\$([1-9A-F])');

/// Maximum number of input combinations per entry.
const int maxCombinations = 600;

const List<String> _strings = <String>[
  "''", "' '", "'a'", "' a '", "'Hello World'", "'hello world'", "'ÀÉ'", "'a,b'", //
  "'abab'", r"'\n'", "'123'", "'1.5'", "'Abba'", "'abba'", "'  a  b  '", "'a.dart'", "'b.txt'",
];
const List<String> _stringArgs = <String>[
  "''", "'a'", "'A'", "'world'", "'WORLD'", "' '", "'b'", "'x'", "'ÀÉ'", "'àé'", "'.'", "'.dart'",
];
const List<String> _ints = <String>['0', '1', '2', '3', '5', '-1', '24', '100'];
const List<String> _nums = <String>['0', '1', '-1', '2', '2.5', '-0.5', '0.0', '-0.0', '100'];
const List<String> _doubles = <String>[
  '0.0', '1.0', '-1.0', '0.5', '2.5', '-0.0', '10.0', 'double.nan', 'double.infinity', //
];
const List<String> _dates = <String>[
  'DateTime(2024, 1, 31)', 'DateTime(2024, 2, 29)', 'DateTime(2023, 12, 31, 23, 59, 59)', //
  'DateTime.utc(2024, 3, 10, 12)', 'DateTime(2024, 1, 1)', 'DateTime(2024, 3, 9, 12)',
  'DateTime(2024, 11, 2, 1, 30)', 'DateTime(2000, 2, 28, 23, 59, 59, 999)', 'DateTime(2024, 6, 15, 8, 5, 3)',
  'DateTime(2024, 6, 15)', 'DateTime(2024, 6, 16)', 'DateTime(2024, 6, 22)', 'DateTime(2024, 6, 23)',
  'DateTime(1900, 1, 1)', 'DateTime(2100, 12, 31)',
];
const List<String> _intLists = <String>[
  '<int>[]', '<int>[1]', '<int>[1, 2, 3]', '<int>[3, 1, 2]', '<int>[0, 0]', '<int>[-1, 2, 5, 4]', //
];
const List<String> _stringLists = <String>[
  '<String>[]', "<String>['a']", "<String>['a', 'b']", "<String>['.dart', '.txt']", "<String>['', 'x']", //
];
const List<String> _nullableIntLists = <String>['<int?>[]', '<int?>[null]', '<int?>[1, null, 2]', '<int?>[1, 2]'];
const List<String> _nestedLists = <String>[
  '<List<int>>[]', '<List<int>>[<int>[1], <int>[2, 3]]', '<List<int>>[<int>[], <int>[1]]', '<List<int>>[<int>[]]', //
];
const List<String> _maps = <String>[
  '<String, int>{}', "<String, int>{'a': 1}", "<String, int>{'a': 1, 'b': 2}", "<String, int>{'a': 1, 'b': 1}", //
];
const List<String> _intPreds = <String>[
  '(int e) => e > 1', '(int e) => e.isEven', '(int e) => true', '(int e) => false', //
];
const List<String> _stringPreds = <String>[
  '(String e) => e.isEmpty', '(String e) => e.length > 1', '(String e) => true', '(String e) => false', //
];

/// Sample literals for [type], or null when no sampler exists.
List<String>? samplesFor(String type, {bool receiver = true}) {
  final bool nullable = type.endsWith('?') && !type.startsWith('bool Function');
  final String base = nullable ? type.substring(0, type.length - 1) : type;
  List<String>? s;
  switch (base) {
    case 'String':
      s = receiver ? _strings : _stringArgs;
    case 'int':
      s = _ints;
    case 'num':
      s = _nums;
    case 'double':
      s = _doubles;
    case 'DateTime':
      s = _dates;
    case 'List<int>':
      s = _intLists;
    case 'List<String>':
      s = _stringLists;
    case 'List<int?>':
      s = _nullableIntLists;
    case 'List<List<int>>':
      s = _nestedLists;
    case 'Map<String, int>':
      s = _maps;
    case 'bool Function(int)':
      s = _intPreds;
    case 'bool Function(String)':
      s = _stringPreds;
  }
  if (s == null) return null;
  return nullable ? <String>['null', ...s] : s;
}

/// Maps a catalog receiver type (`List<T>?`, `Iterable<num>`, `Map<K,V>`) to a
/// concrete sampleable Dart type, or null when not understood.
String? concreteType(String receiverType) {
  String t = receiverType.replaceAll(' ', '');
  if (t.isEmpty) return null;
  final bool nullable = t.endsWith('?');
  if (nullable) t = t.substring(0, t.length - 1);
  String? out;
  switch (t) {
    case 'String' || 'int' || 'num' || 'double' || 'DateTime':
      out = t;
    case 'List<T>' || 'Iterable<T>' || 'Iterable<num>' || 'List<num>' || 'List<int>' || 'Iterable<int>':
      out = 'List<int>';
    case 'List<String>' || 'Iterable<String>':
      out = 'List<String>';
    case 'Iterable<T?>' || 'List<T?>':
      out = 'List<int?>';
    case 'Iterable<Iterable<E>>' || 'List<List<T>>' || 'Iterable<List<T>>':
      out = 'List<List<int>>';
    case 'Map<K,V>' || 'Map<String,int>':
      out = 'Map<String, int>';
  }
  if (out == null) return null;
  return nullable ? '$out?' : out;
}

String _stripNull(String t) => t.endsWith('?') ? t.substring(0, t.length - 1) : t;

String _elementOf(String collectionType) {
  final String t = _stripNull(collectionType);
  if (t == 'List<String>') return 'String';
  if (t == 'List<int?>') return 'int?';
  if (t == 'List<List<int>>') return 'List<int>';
  return 'int';
}

bool _isCollection(String t) => _stripNull(t).startsWith('List<');

/// Builds the typed problem for [e], or explains why it is unsupported.
SynthesisResult synthesise(CatalogEntry e) {
  final String? repl = e.replacement;
  if (e.matcher != 'tokens' || repl == null || e.pattern.isEmpty) {
    return const SynthesisResult.unsupported('not a token template with a replacement');
  }
  final String pattern = e.pattern;
  final Set<String> keys = <String>{
    for (final RegExpMatch m in _holeRe.allMatches(pattern)) m.group(1)!,
    for (final RegExpMatch m in _holeRe.allMatches(repl)) m.group(1)!,
  };
  if (keys.isEmpty) return const SynthesisResult.unsupported('template has no holes');

  // Binders: lambda parameters declared by the pattern, e.g. `($2) =>`, `($2, $3) =>`, `$2 =>`.
  final Set<String> binders = <String>{};
  for (final RegExpMatch m in RegExp(r'\(\s*((?:\$[1-9A-F]\s*,?\s*)+)\)\s*=>').allMatches(pattern)) {
    for (final RegExpMatch h in _holeRe.allMatches(m.group(1)!)) {
      binders.add(h.group(1)!);
    }
  }
  for (final RegExpMatch m in RegExp(r'\$([1-9A-F])\s*=>').allMatches(pattern)) {
    binders.add(m.group(1)!);
  }

  final String? recvType = concreteType(e.receiverType);
  if (recvType == null) return SynthesisResult.unsupported('no sampler for receiver type "${e.receiverType}"');
  final RegExpMatch? rm = RegExp(r'^\s*\$([1-9A-F])\.').firstMatch(repl);
  final String recvKey = rm?.group(1) ?? '1';
  if (!keys.contains(recvKey) || binders.contains(recvKey)) {
    return SynthesisResult.unsupported('cannot locate receiver hole');
  }
  final String recvBase = _stripNull(recvType);
  final bool recvIsString = recvBase == 'String';
  final bool recvIsCollection = _isCollection(recvType);

  final List<String> ordered = keys.toList()..sort();
  final Map<String, String> types = <String, String>{recvKey: recvType};

  String inferType(String k) {
    final String ek = RegExp.escape('\$$k');
    bool has(String body) => RegExp(body.replaceAll('@K', ek)).hasMatch(pattern);
    // Predicate argument of a collection method.
    final RegExpMatch? pm = RegExp(r'\$([1-9A-F])\.(?:where|any|every|firstWhere|lastWhere|removeWhere|takeWhile|skipWhile)\(\s*' + ek + r'\s*\)')
        .firstMatch(pattern);
    if (pm != null) {
      final String? ct = types[pm.group(1)!] ?? (pm.group(1) == recvKey ? recvType : null);
      final String elem = ct != null && _isCollection(ct) ? _elementOf(ct) : 'int';
      return elem == 'String' ? 'bool Function(String)' : 'bool Function(int)';
    }
    if (has(r'@K\.(?:year|month|day|weekday|hour|minute|isSameDay)')) return 'DateTime';
    if (has(r'@K\.(?:toLowerCase|toUpperCase|trim|codeUnits)')) return 'String';
    if (has(r'@K\.(?:any|every|where|expand|reduce|map|sublist|first|last|fold)\b')) {
      return recvIsString ? 'List<String>' : (recvIsCollection ? _stripNull(recvType) : 'List<int>');
    }
    if (has(r'!=\s*null') && has(r'@K\s*!=\s*null') && recvIsCollection) {
      return '${_elementOf(recvType)}?'.replaceAll('??', '?');
    }
    if (has(r'Duration\(\s*\w+:\s*@K') ||
        has(r'(?:substring|sublist|take|skip)\((?:[^(),]*,\s*)?@K\b') ||
        has(r'length\s*-\s*@K')) {
      return 'int';
    }
    if (has(r'[-+*/<>]\s*@K\b') || has(r'@K\s*[-+*/<>]')) {
      if (recvBase == 'num' || recvBase == 'double' || recvBase == 'int') return recvBase;
      return recvIsString ? 'String' : 'num';
    }
    if (has(r'\.(?:contains|startsWith|endsWith|indexOf|lastIndexOf|split|replaceAll|replaceFirst|removeAll)\(\s*@K')) {
      return recvIsString ? 'String' : (recvIsCollection ? _elementOf(recvType) : 'int');
    }
    // Fallback: same type as the receiver, without nullability.
    return _stripNull(recvType);
  }

  final List<HoleSpec> params = <HoleSpec>[];
  for (final String k in ordered) {
    if (binders.contains(k)) continue;
    final String type = types[k] ?? inferType(k);
    final List<String>? lits = samplesFor(type, receiver: k == recvKey);
    if (lits == null) return SynthesisResult.unsupported('no sampler for type "$type" (hole \$$k)');
    params.add(HoleSpec(k, type, List<String>.of(lits), List<String>.of(lits)));
  }
  // Thin the largest sample list until the cross product fits.
  int product() => params.fold<int>(1, (int a, HoleSpec h) => a * h.literals.length);
  final List<List<String>> lits = params.map((HoleSpec h) => h.literals).toList();
  final List<List<String>> labs = params.map((HoleSpec h) => h.labels).toList();
  while (product() > maxCombinations) {
    int big = 0;
    for (int i = 1; i < lits.length; i++) {
      if (lits[i].length > lits[big].length) big = i;
    }
    if (lits[big].length <= 2) break;
    lits[big].removeLast();
    labs[big].removeLast();
  }

  // Dart has no unparenthesised lambda parameters: `$2 => ...` becomes `(b2) => ...`.
  String bare(String s) => s.replaceAllMapped(RegExp(r'(?<![\w$)])\$([1-9A-F])\s*=>'), (Match m) => '(\$${m.group(1)}) =>');
  String subst(String s) => bare(s).replaceAllMapped(_holeRe, (Match m) {
        final String k = m.group(1)!;
        return binders.contains(k) ? 'b$k' : 'h$k';
      });

  final String trimmed = pattern.trim();
  final bool statement = trimmed.endsWith(';') || trimmed.startsWith('if ') || trimmed.startsWith('if(');
  return SynthesisResult.ok(Synthesis(
    params: params,
    original: subst(trimmed),
    replacement: subst(repl.trim()),
    statement: statement,
    resultVariable: statement ? 'h$recvKey' : null,
  ));
}
