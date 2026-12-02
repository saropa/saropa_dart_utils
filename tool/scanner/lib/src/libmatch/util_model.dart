/// Data model of the library reference corpus (one entry per public util member).
library;

import '../json_access.dart';

/// One formal parameter of a util member.
class UtilParam {
  const UtilParam({
    required this.name,
    this.type = 'dynamic',
    this.named = false,
    this.required = true,
    this.defaultText,
  });

  factory UtilParam.fromJson(Map<String, dynamic> j) => UtilParam(
        // WHY: typed reader (json_access) instead of a raw literal-key cast; wrong/missing key -> FormatException, not TypeError.
        name: jsonReq<String>(j, 'n'),
        type: (j['t'] as String?) ?? 'dynamic',
        named: (j['named'] as bool?) ?? false,
        required: (j['req'] as bool?) ?? true,
        defaultText: j['def'] as String?,
      );

  final String name;
  final String type;
  final bool named;

  /// Required positional or `required` named.
  final bool required;
  final String? defaultText;

  bool get hasDefault => defaultText != null;
  bool get nullable => type.endsWith('?') || type == 'dynamic';

  Map<String, dynamic> toJson() => <String, dynamic>{
        'n': name,
        if (type != 'dynamic') 't': type,
        if (named) 'named': true,
        if (!required) 'req': false,
        if (defaultText != null) 'def': defaultText,
      };
}

/// Kind of util member.
enum UtilKind { method, getter, staticMethod, function }

/// A public util member with its canonical template.
class UtilMember {
  UtilMember({
    required this.id,
    required this.category,
    required this.name,
    required this.kind,
    required this.container,
    required this.receiverType,
    required this.params,
    required this.returnType,
    required this.file,
    required this.importUri,
    required this.body,
    required this.bodyIsExpr,
    this.isAsync = false,
    this.doc = '',
    this.flutter = false,
    this.deprecated = false,
    this.matchable = true,
    this.skipReason = '',
    this.tokens = const <String>[],
    this.lits = const <int, String>{},
    this.holeOfToken = const <int>[],
    this.exportedFromBarrel = false,
    this.typeParams = const <String>[],
    this.since,
  });

  factory UtilMember.fromJson(Map<String, dynamic> j) {
    final tk = <String>[
      for (final t in (j['tk'] as List<dynamic>? ?? const <dynamic>[]))
        t as String,
    ];
    final hl = <int>[
      for (final t in (j['hole'] as List<dynamic>? ?? const <dynamic>[]))
        t as int,
    ];
    final lits = <int, String>{};
    final rawLits = j['lits'] as Map<String, dynamic>?;
    // tryParse + FormatException: a non-numeric key means a corrupt index and
    // must fail loudly like the old int.parse did, now with a clear message.
    rawLits?.forEach((k, v) {
      final idx = int.tryParse(k);
      if (idx == null) throw FormatException('invalid literal index key', k);
      lits[idx] = v as String;
    });
    return UtilMember(
      id: jsonReq<String>(j, 'id'),
      category: jsonReq<String>(j, 'cat'),
      name: jsonReq<String>(j, 'name'),
      kind: UtilKind.values.byName(jsonReq<String>(j, 'kind')),
      container: (j['ctr'] as String?) ?? '',
      receiverType: (j['recv'] as String?) ?? '',
      params: [
        for (final p in (j['params'] as List<dynamic>? ?? const <dynamic>[]))
          UtilParam.fromJson(p as Map<String, dynamic>),
      ],
      returnType: (j['ret'] as String?) ?? 'dynamic',
      file: jsonReq<String>(j, 'file'),
      importUri: jsonReq<String>(j, 'import'),
      body: (j['body'] as String?) ?? '',
      bodyIsExpr: (j['expr'] as bool?) ?? true,
      isAsync: (j['async'] as bool?) ?? false,
      doc: (j['doc'] as String?) ?? '',
      flutter: (j['flutter'] as bool?) ?? false,
      deprecated: (j['dep'] as bool?) ?? false,
      matchable: (j['match'] as bool?) ?? true,
      skipReason: (j['skip'] as String?) ?? '',
      tokens: tk,
      lits: lits,
      holeOfToken:
          hl.length == tk.length ? hl : List<int>.filled(tk.length, -1),
      exportedFromBarrel: (j['barrel'] as bool?) ?? false,
      typeParams: <String>[
        for (final t in (j['tp'] as List<dynamic>? ?? const <dynamic>[]))
          t as String,
      ],
      since: j['since'] as String?,
    );
  }

  /// Stable unique id: `<file>#<container>.<name>`.
  final String id;

  /// First directory under `lib/` (e.g. `string`).
  final String category;
  final String name;
  final UtilKind kind;

  /// Extension / class name ('' for top-level functions).
  final String container;

  /// Extended type of an extension member ('' otherwise).
  final String receiverType;
  final List<UtilParam> params;
  final String returnType;

  /// Path relative to `lib/`.
  final String file;
  final String importUri;

  /// Body source (expression text or `{...}` block) with implicit receiver
  /// usage rewritten to `__recv`.
  final String body;
  final bool bodyIsExpr;
  final bool isAsync;
  final String doc;
  final bool flutter;
  final bool deprecated;
  final bool exportedFromBarrel;

  /// Util package version that first shipped this member (null = unknown).
  String? since;

  /// Type parameter names (extension + member) that match any project type.
  final List<String> typeParams;

  /// False for members the matcher cannot use (void, async, unsupported).
  final bool matchable;
  final String skipReason;

  /// Canonical template tokens (normaliser `text`, locals as `$k`).
  final List<String> tokens;

  /// Raw literal values by token index (normalised, see [litValue]).
  final Map<int, String> lits;

  /// For each token: index into [holeNames] when it is a parameter/receiver
  /// hole, else -1.
  final List<int> holeOfToken;

  bool get hasReceiver => kind == UtilKind.method || kind == UtilKind.getter;

  /// Hole names in `$k` order: `__recv` first for instance members.
  List<String> get holeNames => <String>[
        if (hasReceiver) '__recv',
        for (final p in params) p.name,
      ];

  /// Identifier used for each hole inside [body]: parameters named like a
  /// contextual keyword (`source`, `get`, ...) are renamed `__p<i>` because
  /// the shared normaliser never renames those.
  List<String> get bodyNames => <String>[
        if (hasReceiver) '__recv',
        for (var i = 0; i < params.length; i++)
          unrenamedNames.contains(params[i].name) ? '__p$i' : params[i].name,
      ];

  /// Rule id: `lib.<category>.<member>`.
  String get ruleId => 'lib.$category.$name';

  /// Short display name, e.g. `StringExtensions.capitalize`.
  String get qualified => container.isEmpty ? name : '$container.$name';

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'cat': category,
        'name': name,
        'kind': kind.name,
        if (container.isNotEmpty) 'ctr': container,
        if (receiverType.isNotEmpty) 'recv': receiverType,
        'params': params.map((p) => p.toJson()).toList(),
        'ret': returnType,
        'file': file,
        'import': importUri,
        'body': body,
        'expr': bodyIsExpr,
        if (isAsync) 'async': true,
        if (doc.isNotEmpty) 'doc': doc,
        if (flutter) 'flutter': true,
        if (deprecated) 'dep': true,
        if (since != null) 'since': since,
        if (exportedFromBarrel) 'barrel': true,
        if (typeParams.isNotEmpty) 'tp': typeParams,
        if (!matchable) 'match': false,
        if (skipReason.isNotEmpty) 'skip': skipReason,
        if (tokens.isNotEmpty) 'tk': tokens,
        if (lits.isNotEmpty)
          'lits': <String, String>{
            for (final e in lits.entries) '${e.key}': e.value,
          },
        if (holeOfToken.any((h) => h >= 0)) 'hole': holeOfToken,
      };
}

/// Normalised literal value used for exact-literal comparison.
///
/// Simple strings compare by content (quote style ignored); everything else
/// by lexeme.
String litValue(String raw) {
  var s = raw;
  if (s.startsWith('r') && s.length > 1 && (s[1] == "'" || s[1] == '"')) {
    s = s.substring(1);
  }
  if (s.length >= 6 && (s.startsWith("'''") || s.startsWith('"""'))) {
    return 's:${s.substring(3, s.length - 3)}';
  }
  if (s.length >= 2 &&
      (s[0] == "'" || s[0] == '"') &&
      s[s.length - 1] == s[0]) {
    final inner = s.substring(1, s.length - 1);
    if (!inner.contains(r'$')) return 's:$inner';
    // Interpolation: expand `$x` to `${x}` and drop whitespace.
    return 'i:${inner.replaceAllMapped(RegExp(r'\$([A-Za-z_]\w*)'), (m) => '\${${m[1]}}').replaceAll(RegExp(r'\s+'), '')}';
  }
  return s;
}

/// True for canonical token texts that stand for a literal.
bool isLiteralText(String t) {
  if (t.isEmpty) return false;
  final c = t.codeUnitAt(0);
  if (c >= 0x30 && c <= 0x39) return true; // digit
  if (c == 0x27 || c == 0x22) return true; // quote
  return t == 'INT' || t == 'DBL' || t == 'STR' || t == 'STRI';
}

/// Abstraction used for retrieval and literal-tolerant unification.
String abstractOf(String t) {
  if (t.isEmpty) return t;
  final c = t.codeUnitAt(0);
  if (c >= 0x30 && c <= 0x39) return t.contains('.') ? 'DBL' : 'INT';
  if (c == 0x27 || c == 0x22) return 'STR';
  return t;
}

final RegExp localTokenRe = RegExp(r'^\$\d+$');

/// Contextual identifiers the shared normaliser never renames as locals.
const Set<String> unrenamedNames = <String>{
  'abstract',
  'async',
  'base',
  'covariant',
  'deferred',
  'export',
  'extension',
  'external',
  'factory',
  'get',
  'hide',
  'implements',
  'import',
  'inout',
  'interface',
  'late',
  'library',
  'mixin',
  'native',
  'of',
  'on',
  'operator',
  'out',
  'part',
  'patch',
  'required',
  'sealed',
  'set',
  'show',
  'source',
  'static',
  'sync',
  'typedef',
  'when',
  'with',
  'yield',
};

final RegExp _identRe = RegExp(r'[A-Za-z_$][A-Za-z0-9_$]*');

/// Interpolated-string literal value (`i:...`, see [litValue]) with every
/// plain identifier replaced by `_`: equal shapes may still differ in which
/// variable is used, so a shape match alone never proves equivalence.
String interpShape(String v) => v.replaceAllMapped(_identRe, (m) {
      final before = m.start > 0 ? v[m.start - 1] : '';
      return before == '.' ? m[0]! : '_';
    });

/// True when interpolated literals [a] and [b] are equal after consistently
/// renaming identifiers of [a] to those of [b] (one-to-one, recorded in [map]).
/// Identifiers after a `.` must be equal.
bool interpAlphaEqual(
  String a,
  String b,
  Map<String, String> map,
  Set<String> mapped,
) {
  final ta = _identRe.allMatches(a).toList();
  final tb = _identRe.allMatches(b).toList();
  if (ta.length != tb.length) return false;
  if (interpShape(a) != interpShape(b)) return false;
  var ca = 0;
  var cb = 0;
  for (var i = 0; i < ta.length; i++) {
    final x = ta[i];
    final y = tb[i];
    final xs = x[0]!;
    final ys = y[0]!;
    // Text between identifiers must match exactly.
    if (a.substring(ca, x.start) != b.substring(cb, y.start)) return false;
    ca = x.end;
    cb = y.end;
    final qualified = x.start > 0 && a[x.start - 1] == '.';
    if (qualified || xs == ys && !map.containsKey(xs)) {
      if (xs != ys) return false;
      continue;
    }
    final prev = map[xs];
    if (prev != null) {
      if (prev != ys) return false;
    } else {
      if (mapped.contains(ys)) return false;
      map[xs] = ys;
      mapped.add(ys);
    }
  }
  return a.substring(ca) == b.substring(cb);
}
