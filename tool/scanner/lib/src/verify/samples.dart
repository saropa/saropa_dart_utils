/// Input synthesis for catalog verification: infers a Dart type per template
/// hole from the entry's receiver type and the way the hole is used, then
/// supplies edge-case sample literals for that type.
library;

import '../catalog/catalog.dart';
import 'signatures.dart';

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
    this.target,
    this.preamble,
  });

  /// Generated declarations (e.g. a stand-in enum) emitted before the functions.
  final String? preamble;

  /// The util member the replacement calls (when found via the signature index).
  final SigMember? target;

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
  "''",
  "' '",
  "'a'",
  "' a '",
  "'Hello World'",
  "'hello world'",
  "'ÀÉ'",
  "'a,b'", //
  "'abab'",
  r"'\n'",
  "'123'",
  "'1.5'",
  "'Abba'",
  "'abba'",
  "'  a  b  '",
  "'a.dart'",
  "'b.txt'", //
  "'true'", "'TRUE'", "'False'", "'false'", "' true'", "'yes'",
];
const List<String> _stringArgs = <String>[
  "''",
  "'a'",
  "'A'",
  "'world'",
  "'WORLD'",
  "' '",
  "'b'",
  "'x'",
  "'ÀÉ'",
  "'àé'",
  "'.'",
  "'.dart'",
];
const List<String> _ints = <String>['0', '1', '2', '3', '5', '-1', '24', '100'];
const List<String> _nums = <String>[
  '0',
  '1',
  '-1',
  '2',
  '2.5',
  '-0.5',
  '0.0',
  '-0.0',
  '100',
];
const List<String> _doubles = <String>[
  '0.0',
  '1.0',
  '-1.0',
  '0.5',
  '2.5',
  '-0.0',
  '10.0',
  'double.nan',
  'double.infinity', //
];
const List<String> _dates = <String>[
  'DateTime(2024, 1, 31)',
  'DateTime(2024, 2, 29)',
  'DateTime(2023, 12, 31, 23, 59, 59)', //
  'DateTime.utc(2024, 3, 10, 12)',
  'DateTime(2024, 1, 1)',
  'DateTime(2024, 3, 9, 12)',
  'DateTime(2024, 11, 2, 1, 30)',
  'DateTime(2000, 2, 28, 23, 59, 59, 999)',
  'DateTime(2024, 6, 15, 8, 5, 3)',
  'DateTime(2024, 6, 15)',
  'DateTime(2024, 6, 16)',
  'DateTime(2024, 6, 22)',
  'DateTime(2024, 6, 23)',
  'DateTime(1900, 1, 1)',
  'DateTime(2100, 12, 31)',
  'DateTime.utc(1970)',
  'DateTime(1970)',
  'DateTime.utc(1970, 1, 1, 0, 0, 1)',
  'DateTime.utc(1970, 1, 2)',
];

// ---------------------------------------------------------------------------
// Type-driven sample generation
// ---------------------------------------------------------------------------

const List<String> _durations = <String>[
  'Duration.zero',
  'const Duration(seconds: 1)',
  'const Duration(minutes: 90)',
  'const Duration(days: 1, hours: 2)', //
  'const Duration(microseconds: 1)',
  'const Duration(seconds: -5)',
  'const Duration(days: 400)',
  'const Duration(hours: 25, minutes: 61, seconds: 61)',
];
const List<String> _uris = <String>[
  "Uri.parse('http://a.com/p?q=1#f')",
  "Uri.parse('http://a.com')",
  "Uri.parse('a/b')",
  "Uri.parse('https://x.org/a?b=c&d=e')",
  'Uri()', //
];
const List<String> _objects = <String>[
  'null',
  '1',
  "'a'",
  '1.5',
  'true',
  '<int>[1]',
  "<String, dynamic>{'a': 1}",
  '<dynamic>[]',
  "'1'",
  '0',
  "''",
  '<String, dynamic>{}', //
  '<dynamic>[1, 2]', '-3', 'double.nan', 'Object()', 'false',
];
const List<String> _bools = <String>['true', 'false'];
const List<String> _nowDates = <String>[
  'DateTime.now()',
  'DateTime.now().subtract(const Duration(days: 1))',
  'DateTime.now().add(const Duration(days: 1))', //
  'DateTime.now().subtract(const Duration(hours: 5))',
  'DateTime.now().add(const Duration(hours: 5))',
  'DateTime.now().subtract(const Duration(days: 40))',
  'DateTime.now().add(const Duration(days: 40))',
  'DateTime(DateTime.now().year, 1, 1)',
  'DateTime(DateTime.now().year, 12, 31, 23, 59)',
];

/// Element pools (scalar element types) used to build collection samples.
List<String>? _pool(String elem) {
  switch (elem) {
    case 'int':
      return <String>['1', '2', '3', '0', '-1', '5', '4'];
    case 'num':
      return <String>['1', '2.5', '3', '0', '-1.5', '4', '1'];
    case 'double':
      return <String>['1.5', '2.0', '3.5', '0.0', '-1.0', '4.25', '1.5'];
    case 'String':
      return <String>["'a'", "'b'", "''", "'ab'", "'Hello'", "'abc'", "'b'"];
    case 'bool':
      return <String>[
        'true',
        'false',
        'true',
        'false',
        'true',
        'false',
        'true',
      ];
    case 'DateTime':
      return <String>[
        'DateTime(2024, 1, 1)',
        'DateTime(2024, 6, 15)',
        'DateTime(2023, 12, 31)',
        'DateTime(2024, 2, 29)',
        'DateTime(2000, 1, 1)',
        'DateTime(2024, 6, 16)',
        'DateTime(2024, 6, 15)',
      ];
    case 'Duration':
      return <String>[
        'const Duration(seconds: 1)',
        'Duration.zero',
        'const Duration(hours: 2)',
        'const Duration(days: 1)',
        'const Duration(minutes: 5)',
        'const Duration(seconds: -3)',
        'Duration.zero',
      ];
    case 'Object':
    case 'dynamic':
      return <String>[
        '1',
        "'a'",
        '2.5',
        'true',
        '<int>[1]',
        "<String, int>{'a': 1}",
        '1',
      ];
  }
  return null;
}

String _eT(String t) => t.endsWith('?') ? t.substring(0, t.length - 1) : t;

/// Splits `A, B` at the top level (outside <>, (), []).
List<String> splitTop(String s, {String sep = ','}) {
  final List<String> out = <String>[];
  int depth = 0;
  int start = 0;
  for (int i = 0; i < s.length; i++) {
    final String c = s[i];
    if (c == '<' || c == '(' || c == '[' || c == '{') {
      depth++;
    } else if (c == '>' || c == ')' || c == ']' || c == '}') {
      if (!(c == '>' && i > 0 && s[i - 1] == '=')) depth--;
    } else if (c == sep && depth == 0) {
      out.add(s.substring(start, i).trim());
      start = i + 1;
    }
  }
  final String last = s.substring(start).trim();
  if (last.isNotEmpty || out.isNotEmpty) out.add(last);
  return out;
}

/// `int e` -> `int`; `Map<String, int> m` -> `Map<String, int>`; `int` stays.
String _dropParamName(String a) {
  final String t = a.trim();
  int depth = 0;
  int lastSpace = -1;
  for (int i = 0; i < t.length; i++) {
    final String c = t[i];
    if (c == '<' || c == '(') depth++;
    if (c == '>' || c == ')') depth--;
    if (c == ' ' && depth == 0) lastSpace = i;
  }
  if (lastSpace < 0) return t;
  final String tail = t.substring(lastSpace + 1);
  if (RegExp(r'^[a-z_]\w*$').hasMatch(tail) && tail != 'Function')
    return t.substring(0, lastSpace).trim();
  return t;
}

/// `bool Function(int, String)?` -> (ret `bool`, args `[int, String]`) or null.
({String ret, List<String> args, bool nullable})? parseFunctionType(String t) {
  String s = t.trim();
  final bool nullable = s.endsWith('?');
  if (nullable) s = s.substring(0, s.length - 1).trim();
  final int i = s.indexOf(' Function(');
  if (i < 0 || !s.endsWith(')')) return null;
  final String ret = s.substring(0, i).trim();
  final String inner = s.substring(i + ' Function('.length, s.length - 1);
  return (
    ret: ret,
    args: inner.trim().isEmpty
        ? <String>[]
        : splitTop(inner).map(_dropParamName).toList(),
    nullable: nullable,
  );
}

/// Collection samples built from the element pool [pool] (non-null elements).
List<String> _collections(
  String kind,
  String elem,
  List<String> pool, {
  required bool nullElems,
  bool large = true,
}) {
  final String e = elem;
  String lit(List<String> xs) =>
      kind == 'Set' ? '<$e>{${xs.join(', ')}}' : '<$e>[${xs.join(', ')}]';
  final List<List<String>> shapes = <List<String>>[
    <String>[],
    <String>[pool[0]],
    <String>[pool[1], pool[2]],
    <String>[pool[1], pool[1]],
    <String>[pool[1], pool[2], pool[3]],
    <String>[pool[3], pool[1], pool[2]],
    <String>[pool[0], pool[1], pool[0], pool[2]],
    <String>[pool[4], pool[5], pool[1], pool[6]],
  ];
  final List<String> out = <String>[
    for (final List<String> s in shapes) lit(s),
  ];
  if (nullElems && kind != 'Set') {
    out.addAll(<String>[
      lit(<String>['null']),
      lit(<String>['null', 'null']),
      lit(<String>[pool[1], 'null', pool[2]]),
      lit(<String>['null', pool[1]]),
    ]);
  } else if (nullElems) {
    out.addAll(<String>[
      lit(<String>['null']),
      lit(<String>[pool[1], 'null']),
    ]);
  }
  if (large) {
    final String gen = '<$e>[${pool.take(5).join(', ')}]';
    out.add(
      kind == 'Set'
          ? '$gen.toSet()'
          : 'List<$e>.generate(40, (int i) => $gen[i % 5])',
    );
  }
  if (kind == 'Iterable') {
    out
      ..add('<$e>{${pool[1]}, ${pool[2]}, ${pool[3]}}')
      ..add('<$e>[${pool[1]}, ${pool[2]}, ${pool[1]}].map((e) => e)');
  }
  return out;
}

List<String>? _functionSamples(String ret, List<String> args) {
  final String r = _eT(ret);
  final bool rNull = ret.endsWith('?');
  if (args.length == 1) {
    final String a = args.single;
    final String at = _eT(a);
    final String p = '$a e';
    final bool aNull = a.endsWith('?');
    final String v = aNull ? '(e!)' : 'e';
    List<String> fns(List<String> bodies) => <String>[
      for (final String b in bodies) '($p) => $b',
    ];
    if (at == 'int' || at == 'num' || at == 'double') {
      final String b = v;
      if (r == 'bool')
        return fns(<String>['$b > 1', '$b.isNegative', 'true', 'false']);
      if (r == 'int' || r == 'num' || r == 'double') {
        if (rNull)
          return fns(<String>[
            '$b > 1 ? $b * 2 : null',
            'null',
            b,
            '$b.isEven ? $b : null',
          ]);
        return fns(<String>[b, '$b * 2', '$b - 3', '-$b']);
      }
      if (r == 'String')
        return fns(<String>["'\$$b'", "'k'", "($b % 2).toString()"]);
      if (r == 'Object' || r == 'dynamic') return fns(<String>[b, 'null', '1']);
      return null;
    }
    if (at == 'String') {
      final String b = aNull ? '(e!)' : 'e';
      if (r == 'bool')
        return fns(<String>['$b.isEmpty', '$b.length > 1', 'true', 'false']);
      if (r == 'String')
        return fns(<String>[
          b,
          '$b.toUpperCase()',
          "'k'",
          "$b.length > 1 ? 'x' : 'y'",
        ]);
      if (r == 'int' || r == 'num') {
        if (rNull)
          return fns(<String>[
            '$b.isEmpty ? null : $b.length',
            'null',
            '$b.length',
          ]);
        return fns(<String>['$b.length', '1', '$b.length * 2']);
      }
      if (r == 'Object' || r == 'dynamic') return fns(<String>[b, 'null', '1']);
      return null;
    }
    if (at == 'bool') {
      if (r == 'bool') return fns(<String>['e', '!e', 'true']);
      return null;
    }
    if (at.startsWith('List<') || at.startsWith('Iterable<')) {
      if (r == 'bool') return fns(<String>['e.isEmpty', 'true', 'false']);
      if (r == 'int') return fns(<String>['e.length', '0']);
      return null;
    }
    if (at == 'DateTime') {
      if (r == 'bool')
        return fns(<String>['e.year > 2000', 'e.isUtc', 'true', 'false']);
      if (r == 'int' || r == 'num') return fns(<String>['e.year', 'e.month']);
      return null;
    }
    if (at == 'Object' || at == 'dynamic') {
      if (r == 'bool') return fns(<String>['e != null', 'true', 'false']);
      return fns(<String>['e']);
    }
    return null;
  }
  if (args.length == 2) {
    final String a = _eT(args[0]);
    final String b = _eT(args[1]);
    final String sig = '${args[0]} a, ${args[1]} b';
    List<String> fns(List<String> bodies) => <String>[
      for (final String x in bodies) '($sig) => $x',
    ];
    if (r == 'int' && a == b && (a == 'int' || a == 'num'))
      return fns(<String>['a - b', 'b - a', '0', 'a.compareTo(b)']);
    if (r == 'int' && a == 'String' && b == 'String')
      return fns(<String>[
        'a.compareTo(b)',
        'b.compareTo(a)',
        'a.length - b.length',
        '0',
      ]);
    if ((a == 'int' && b == 'int') && (r == 'int' || r == 'num'))
      return fns(<String>['a + b', 'a * b']);
    if (a == 'int' && (b == 'int' || b == 'num') && (r == 'int' || r == 'num'))
      return fns(<String>['a + b']);
    if (a == 'int' && b == 'String' && r == 'String')
      return fns(<String>["'\$a\$b'", 'b']);
    if (a == 'int' && b == 'int' && r == 'bool')
      return fns(<String>['a < b', 'true', 'false']);
    if (a == 'String' && b == 'int' && r == 'bool')
      return fns(<String>['a.length > b', 'true', 'false']);
    if (a == 'String' && b == 'int')
      return fns(<String>["a + b.toString()", 'a']);
    if (r == 'bool' && a == b) return fns(<String>['a == b', 'true', 'false']);
    if (r == 'Object' || r == 'dynamic') return fns(<String>['a', 'null']);
    return null;
  }
  if (args.isEmpty) {
    final String? lit = switch (r) {
      'int' || 'num' => '1',
      'double' => '1.5',
      'String' => "'v'",
      'bool' => 'true',
      'Object' || 'dynamic' => '1',
      _ => null,
    };
    if (lit == null) return null;
    return <String>['() => $lit', if (rNull) '() => null'];
  }
  return null;
}

/// Sample literals for [type], or null when no sampler exists.
List<String>? samplesFor(String type, {bool receiver = true}) {
  final String t0 = type.trim();
  final ({String ret, List<String> args, bool nullable})? fn =
      parseFunctionType(t0);
  if (fn != null) {
    final List<String>? f = _functionSamples(fn.ret, fn.args);
    if (f == null) return null;
    return fn.nullable ? <String>['null', ...f] : f;
  }
  final bool nullable = t0.endsWith('?');
  final String base = nullable ? t0.substring(0, t0.length - 1) : t0;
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
    case 'bool':
      s = _bools;
    case 'DateTime':
      s = _dates;
    case 'Duration':
      s = _durations;
    case 'Uri':
      s = _uris;
    case 'Object' || 'dynamic':
      s = _objects.where((String x) => x != 'null').toList();
    default:
      s = _generic(base);
  }
  if (s == null) return null;
  return nullable || base == 'dynamic' ? <String>['null', ...s] : s;
}

List<String>? _generic(String base) {
  final RegExpMatch? cm = RegExp(r'^(List|Iterable|Set)<(.+)>$')
      .firstMatch(base);
  if (cm != null) {
    final String kind = cm.group(1)!;
    final String elem = cm.group(2)!.trim();
    final bool nullElems = elem.endsWith('?');
    final String e0 = _eT(elem);
    final List<String>? pool = _pool(e0);
    if (pool != null)
      return _collections(kind, elem, pool, nullElems: nullElems);
    // Nested collections: elements are small collections of the inner type.
    final List<String>? inner = samplesFor(e0);
    if (inner == null || inner.length < 7) return null;
    final List<String> ip = <String>[
      inner[0],
      inner[1],
      inner[2],
      inner[4],
      inner[1],
      inner[2],
      inner[3],
    ];
    return _collections(kind, elem, ip, nullElems: nullElems, large: false);
  }
  final RegExpMatch? mm = RegExp(r'^Map<(.+)>$').firstMatch(base);
  if (mm != null) {
    final List<String> kv = splitTop(mm.group(1)!);
    if (kv.length != 2) return null;
    final String k = kv[0];
    final String v = kv[1];
    final List<String>? kp = _pool(_eT(k));
    final List<String>? vp = _pool(_eT(v));
    if (kp == null || vp == null || kp.length < 4) return null;
    String m(List<(String, String)> ps) =>
        '<$k, $v>{${ps.map(((String, String) x) => '${x.$1}: ${x.$2}').join(', ')}}';
    return <String>[
      m(<(String, String)>[]),
      m(<(String, String)>[(kp[1], vp[1])]),
      m(<(String, String)>[(kp[1], vp[1]), (kp[2], vp[2])]),
      m(<(String, String)>[(kp[1], vp[1]), (kp[2], vp[1])]),
      m(<(String, String)>[(kp[3], vp[0]), (kp[1], vp[2]), (kp[0], vp[3])]),
      if (v.endsWith('?'))
        m(<(String, String)>[(kp[1], 'null'), (kp[2], vp[1])]),
      if (v.endsWith('?')) m(<(String, String)>[(kp[1], 'null')]),
      if (_eT(k) == 'String' || _eT(k) == 'int')
        '<$k, $v>{for (int i = 0; i < 30; i++) ${_eT(k) == 'String' ? "'k\$i'" : 'i'}: ${vp[1]}}',
    ];
  }
  return null;
}

/// Maps a catalog receiver type (`List<T>?`, `Iterable<num>`, `Map<K,V>`, raw
/// `List`) to a concrete sampleable Dart type, or null when not understood.
String? concreteType(String receiverType) {
  String t = receiverType.replaceAll(' ', '');
  if (t.isEmpty) return null;
  final bool nullable = t.endsWith('?');
  if (nullable) t = t.substring(0, t.length - 1);
  String? out;
  switch (t) {
    case 'String' ||
        'int' ||
        'num' ||
        'double' ||
        'DateTime' ||
        'Duration' ||
        'bool' ||
        'Uri':
      out = t;
    case 'List<T>' ||
        'Iterable<T>' ||
        'Iterable<num>' ||
        'List<num>' ||
        'List<int>' ||
        'Iterable<int>' ||
        'List' ||
        'Iterable':
      out = 'List<int>';
    case 'List<String>' || 'Iterable<String>':
      out = 'List<String>';
    case 'Iterable<T?>' || 'List<T?>':
      out = 'List<int?>';
    case 'Iterable<Iterable<E>>' || 'List<List<T>>' || 'Iterable<List<T>>':
      out = 'List<List<int>>';
    case 'Map<K,V>' || 'Map<String,int>' || 'Map':
      out = 'Map<String, int>';
  }
  if (out == null) return null;
  return nullable ? '$out?' : out;
}

String _stripNull(String t) =>
    t.endsWith('?') ? t.substring(0, t.length - 1) : t;

String _elementOf(String collectionType) {
  final String t = _stripNull(collectionType);
  final RegExpMatch? m = RegExp(r'^(?:List|Iterable|Set)<(.+)>$').firstMatch(t);
  if (m != null) return m.group(1)!;
  final RegExpMatch? mm = RegExp(r'^Map<(.+)>$').firstMatch(t);
  if (mm != null) return splitTop(mm.group(1)!).last;
  return 'int';
}

bool _isCollection(String t) =>
    RegExp(r'^(?:List|Iterable|Set)<').hasMatch(_stripNull(t));

// ---------------------------------------------------------------------------
// Signature-derived hints
// ---------------------------------------------------------------------------

class _Hints {
  final Map<String, String> types = <String, String>{};

  /// Receiver hole key when the replacement is `$K.member...`.
  String? recvKey;
  String? onType;
  SigMember? member;
}

String _expandTypedefs(String type, SigIndex sigs) {
  String out = type;
  for (int round = 0; round < 3; round++) {
    bool changed = false;
    out = out.replaceAllMapped(
      RegExp(r'\b([A-Z]\w*)(?:<((?:[^<>]|<[^<>]*>)*)>)?'),
      (Match m) {
        final td = sigs.typedefs[m.group(1)!];
        if (td == null) return m.group(0)!;
        changed = true;
        final List<String> args = m.group(2) == null
            ? <String>[]
            : splitTop(m.group(2)!);
        String body = td.body;
        for (int i = 0; i < td.params.length; i++) {
          body = body.replaceAll(
            RegExp('\\b${RegExp.escape(td.params[i])}\\b'),
            i < args.length ? args[i] : 'int',
          );
        }
        return body;
      },
    );
    if (!changed) break;
  }
  return out;
}

/// Function types lose their parameter names: `bool Function(int e)?` -> `bool Function(int)?`.
String _canonFn(String t) {
  final ({String ret, List<String> args, bool nullable})? f = parseFunctionType(
    t,
  );
  if (f == null) return t;
  return '${f.ret} Function(${f.args.join(', ')})${f.nullable ? '?' : ''}';
}

String _inst(String type, Map<String, String> vars) {
  String out = type;
  vars.forEach((String k, String v) {
    out = out.replaceAllMapped(
      RegExp('(?<![\\w\$.])${RegExp.escape(k)}(?![\\w])'),
      (Match _) => v,
    );
  });
  return out;
}

Map<String, String> _varDefaults(SigMember m) {
  final Map<String, String> vars = <String, String>{};
  final bool mapOn = (m.onType ?? '').startsWith('Map<');
  m.typeVars.forEach((String name, String bound) {
    String d = 'int';
    if (bound.startsWith('String')) d = 'String';
    if (mapOn && name == 'K') d = 'String';
    if (bound.startsWith('Enum')) d = 'int';
    vars[name] = d;
  });
  return vars;
}

/// Index of the `)` matching the `(` at [open].
int _matchParen(String s, int open) {
  int d = 0;
  for (int i = open; i < s.length; i++) {
    if (s[i] == '(') d++;
    if (s[i] == ')') {
      d--;
      if (d == 0) return i;
    }
  }
  return -1;
}

_Hints _deriveHints(
  CatalogEntry e,
  String repl,
  SigIndex sigs,
  Set<String> binders,
) {
  final _Hints h = _Hints();
  String r = repl.trim();
  if (r.startsWith('!')) r = r.substring(1).trim();
  String? recvKey;
  String? owner;
  bool implicitEnumRecv = false;
  String name;
  String argSrc = '';
  // `$1.values.member(...)`: `$1` is an enum TYPE hole; the receiver is its values.
  final RegExpMatch? ev = RegExp(r'^\$([1-9A-F])\.values\.').firstMatch(r);
  if (ev != null) r = r.substring(ev.end);
  final RegExpMatch? ra = ev != null
      ? null
      : RegExp(r'^\$([1-9A-F])\.([A-Za-z_]\w*)').firstMatch(r);
  int after;
  if (ra != null) {
    recvKey = ra.group(1);
    name = ra.group(2)!;
    after = ra.end;
  } else if (ev != null) {
    final RegExpMatch? rb = RegExp(r'^([A-Za-z_]\w*)').firstMatch(r);
    if (rb == null) return h;
    name = rb.group(1)!;
    after = rb.end;
    implicitEnumRecv = true;
  } else {
    final RegExpMatch? rb = RegExp(
      r'^(?:([A-Za-z_]\w*)\.)?([A-Za-z_]\w*)\s*(?:<[^()]*?>)?(?=\()',
    ).firstMatch(r);
    if (rb == null) return h;
    owner = rb.group(1);
    name = rb.group(2)!;
    after = rb.end;
  }
  if (after < r.length && r[after] == '(') {
    final int close = _matchParen(r, after);
    if (close > 0) argSrc = r.substring(after + 1, close);
  }
  final List<SigMember> cands = sigs.lookup(e.import, name, owner: owner);
  if (cands.isEmpty) return h;
  SigMember? m;
  final String rt = e.receiverType.replaceAll(RegExp(r'[<?].*'), '');
  if (recvKey != null || implicitEnumRecv) {
    final List<SigMember> inst = cands
        .where((SigMember c) => !c.isStatic && c.onType != null)
        .toList();
    if (inst.isEmpty) return h;
    m = inst.firstWhere(
      (SigMember c) => rt.isNotEmpty && c.onType!.startsWith(rt),
      orElse: () => inst.first,
    );
  } else {
    final List<SigMember> st = cands
        .where((SigMember c) => c.isStatic || c.onType == null)
        .toList();
    if (st.isEmpty) return h;
    m = st.first;
  }
  h.member = m;
  final Map<String, String> vars = _varDefaults(m);
  if (recvKey != null) {
    String on = _inst(_expandTypedefs(m.onType!, sigs), vars);
    if (on.startsWith('Iterable<') &&
        RegExp(
          '\\\$$recvKey(?:\\.(?:asMap|sort|sublist|removeAt|removeLast|insert|indexWhere)\\b|\\[)',
        ).hasMatch(e.pattern))
      on = 'List<${on.substring(9)}';
    final bool dotted =
        RegExp('\\\$${recvKey}\\.').hasMatch(e.pattern) ||
        RegExp('\\\$${recvKey}\\.').hasMatch(repl);
    if (on.endsWith('?') &&
        dotted &&
        !RegExp('\\\$$recvKey\\?\\.').hasMatch(e.pattern))
      on = on.substring(0, on.length - 1);
    h.recvKey = recvKey;
    h.onType = on;
    h.types[recvKey] = on;
  }
  final List<SigParam> positional = m.params
      .where((SigParam p) => !p.named)
      .toList();
  int pi = 0;
  for (final String raw in argSrc.isEmpty ? <String>[] : splitTop(argSrc)) {
    String a = raw.trim();
    SigParam? sp;
    final RegExpMatch? nm = RegExp(
      r'^([A-Za-z_]\w*)\s*:\s*(.*)$',
      dotAll: true,
    ).firstMatch(a);
    if (nm != null) {
      final String pn = nm.group(1)!;
      a = nm.group(2)!.trim();
      for (final SigParam q in m.params) {
        if (q.name == pn) sp = q;
      }
    } else if (pi < positional.length) {
      sp = positional[pi++];
    }
    if (sp == null) continue;
    final String pt = _canonFn(_inst(_expandTypedefs(sp.type, sigs), vars));
    final RegExpMatch? hm = RegExp(r'^\$([1-9A-F])$').firstMatch(a);
    if (hm != null) {
      String t = pt;
      // A pattern with no null handling at all cannot be sampled with null.
      final bool nullAware = RegExp(r'\bnull\b|\?\.|\?\?').hasMatch(e.pattern);
      if (!nullAware && t.endsWith('?') && parseFunctionType(t) == null)
        t = t.substring(0, t.length - 1);
      if (!binders.contains(hm.group(1))) h.types[hm.group(1)!] = t;
      continue;
    }
    // Lambda whose whole body is a single hole.
    final RegExpMatch? lm = RegExp(
      r'^(?:\(([^()]*)\)|\$[1-9A-F])\s*=>\s*\$([1-9A-F])$',
    ).firstMatch(a);
    if (lm != null) {
      final String k = lm.group(2)!;
      final String params = lm.group(1) ?? 'x';
      final int n = params.trim().isEmpty ? 0 : params.split(',').length;
      final ({String ret, List<String> args, bool nullable})? ft =
          parseFunctionType(pt);
      if (ft != null && !binders.contains(k)) {
        h.types[k] = n == 0 ? ft.ret : pt;
      }
    }
  }
  return h;
}

// ---------------------------------------------------------------------------
// Synthesis
// ---------------------------------------------------------------------------

/// Removes one element from a sample list at a middle index, keeping the first
/// and last (so edge cases at both ends survive thinning).
void _thin(List<String> lits, List<String> labs) {
  final int i = lits.length <= 3 ? lits.length - 1 : (lits.length ~/ 2);
  lits.removeAt(i);
  labs.removeAt(i);
}

/// Builds the typed problem for [e], or explains why it is unsupported. With
/// [sigs], hole types come from the real signature of the replacement member.
SynthesisResult synthesise(CatalogEntry e, {SigIndex? sigs}) {
  final String? repl = e.replacement;
  if (e.matcher != 'tokens' || repl == null || e.pattern.isEmpty) {
    return const SynthesisResult.unsupported(
      'not a token template with a replacement',
    );
  }
  final String pattern = e.pattern;
  final Set<String> keys = <String>{
    for (final RegExpMatch m in _holeRe.allMatches(pattern)) m.group(1)!,
    for (final RegExpMatch m in _holeRe.allMatches(repl)) m.group(1)!,
  };
  if (keys.isEmpty)
    return const SynthesisResult.unsupported(
      'template has no holes (nothing to sample; non-deterministic or constant)',
    );

  // Binders: lambda parameters declared by the pattern, e.g. `($2) =>`, `($2, $3) =>`, `$2 =>`.
  final Set<String> binders = <String>{};
  for (final String text in <String>[pattern, repl]) {
    for (final RegExpMatch m in RegExp(
      r'\(\s*((?:\$[1-9A-F]\s*,?\s*)+)\)\s*=>',
    ).allMatches(text)) {
      for (final RegExpMatch h in _holeRe.allMatches(m.group(1)!)) {
        binders.add(h.group(1)!);
      }
    }
    for (final RegExpMatch m in RegExp(r'\$([1-9A-F])\s*=>').allMatches(text)) {
      binders.add(m.group(1)!);
    }
  }

  final _Hints hints = sigs == null
      ? _Hints()
      : _deriveHints(e, repl, sigs, binders);

  // Expression holes: a non-binder hole in the body of a replacement lambda
  // `($X) => ... $K ...` becomes a function-typed parameter applied to $X.
  final Map<String, List<String>> funcHoles = <String, List<String>>{};
  for (final RegExpMatch m in RegExp(
    r'\(\s*((?:\$[1-9A-F]\s*,?\s*)+)\)\s*=>',
  ).allMatches(repl)) {
    final List<String> bs = <String>[
      for (final RegExpMatch h in _holeRe.allMatches(m.group(1)!)) h.group(1)!,
    ];
    int depth = 0;
    int i = m.end;
    final int start = i;
    for (; i < repl.length; i++) {
      final String c = repl[i];
      if (c == '(' || c == '[' || c == '{') depth++;
      if (c == ')' || c == ']' || c == '}') {
        if (depth == 0) break;
        depth--;
      }
      if (c == ',' && depth == 0) break;
    }
    for (final RegExpMatch h in _holeRe.allMatches(repl.substring(start, i))) {
      final String k = h.group(1)!;
      if (!binders.contains(k)) funcHoles.putIfAbsent(k, () => bs);
    }
  }
  // Member-name holes (`$2.$4`) are sampled as the identifier `length`.
  final Set<String> nameHoles = <String>{
    for (final RegExpMatch m in RegExp(
      r'(?<=[\w)\]])\.\$([1-9A-F])\b(?!\()',
    ).allMatches(pattern))
      m.group(1)!,
  };

  // Enum TYPE holes (`$1.values...`) are replaced by a generated stand-in enum.
  final Set<String> enumKeys = <String>{
    for (final String k in keys)
      if (RegExp('\\\$$k\\.values\\b').hasMatch(pattern) ||
          RegExp('\\\$$k\\.values\\b').hasMatch(repl))
        k,
  };
  String? recvType = hints.recvKey != null ? hints.types[hints.recvKey!] : null;
  final RegExpMatch? rm = RegExp(r'^\s*!?\s*\$([1-9A-F])\.').firstMatch(repl);
  String? recvKey = rm?.group(1);
  if (recvKey != null && enumKeys.contains(recvKey)) recvKey = null;
  recvType ??= enumKeys.isNotEmpty ? null : concreteType(e.receiverType);
  if (recvKey == null &&
      hints.types.isEmpty &&
      recvType != null &&
      enumKeys.isEmpty)
    recvKey = '1';
  if (recvKey == null) {
    // Static / top-level replacement: every hole must be typed by the signature.
    if (hints.types.isEmpty) {
      return SynthesisResult.unsupported(
        recvType == null
            ? 'no sampler for receiver type "${e.receiverType}"'
            : 'cannot locate receiver hole',
      );
    }
  } else if (recvType == null) {
    return SynthesisResult.unsupported(
      'no sampler for receiver type "${e.receiverType}"',
    );
  }
  if (recvKey != null &&
      (!keys.contains(recvKey) || binders.contains(recvKey))) {
    return const SynthesisResult.unsupported('cannot locate receiver hole');
  }
  if (nameHoles.isNotEmpty && recvType != null && _isCollection(recvType)) {
    recvType = recvType.endsWith('?') ? 'List<String>?' : 'List<String>';
    if (recvKey != null) hints.types[recvKey] = recvType;
  }
  final String recvBase = recvType == null ? '' : _stripNull(recvType);
  final bool recvIsString = recvBase == 'String';
  final bool recvIsCollection = recvType != null && _isCollection(recvType);
  final String recvElem = recvIsCollection ? _elementOf(recvType) : 'int';

  final List<String> ordered = keys.toList()..sort();
  final Map<String, String> types = <String, String>{
    if (recvKey != null) recvKey: recvType!,
  };

  String inferType(String k) {
    final String ek = RegExp.escape('\$$k');
    bool has(String body) =>
        RegExp(body.replaceAll('@K', ek)).hasMatch(pattern);
    // Predicate argument of a collection method.
    final RegExpMatch? pm = RegExp(
      r'\$([1-9A-F])\.(?:where|any|every|firstWhere|lastWhere|removeWhere|takeWhile|skipWhile)\(\s*' +
          ek +
          r'\s*\)',
    ).firstMatch(pattern);
    if (pm != null) {
      final String? ct =
          types[pm.group(1)!] ?? (pm.group(1) == recvKey ? recvType : null);
      final String elem = ct != null && _isCollection(ct)
          ? _elementOf(ct)
          : 'int';
      return 'bool Function(${_stripNull(elem) == 'String'
          ? 'String'
          : _stripNull(elem) == 'int'
          ? 'int'
          : elem})';
    }
    if (has(r'@K\('))
      return recvIsCollection
          ? 'bool Function($recvElem)'
          : 'bool Function(int)';
    if (has(r'@K\.(?:year|month|day|weekday|hour|minute|isSameDay)'))
      return 'DateTime';
    if (has(r'@K\.(?:toLowerCase|toUpperCase|trim|codeUnits)')) return 'String';
    if (has(
      r'@K\.(?:any|every|where|expand|reduce|map|sublist|first|last|fold)\b',
    )) {
      return recvIsString
          ? 'List<String>'
          : (recvIsCollection ? _stripNull(recvType!) : 'List<int>');
    }
    if (has(r'!=\s*null') && has(r'@K\s*!=\s*null') && recvIsCollection) {
      return '$recvElem?'.replaceAll('??', '?');
    }
    if (has(r'Duration\(\s*\w+:\s*@K') ||
        has(r'(?:substring|sublist|take|skip)\((?:[^(),]*,\s*)?@K\b') ||
        has(r'length\s*-\s*@K')) {
      return 'int';
    }
    if (has(r'[-+*/<>]\s*@K\b') || has(r'@K\s*[-+*/<>]')) {
      if (recvBase == 'num' || recvBase == 'double' || recvBase == 'int')
        return recvBase;
      return recvIsString ? 'String' : 'num';
    }
    if (has(
      r'\.(?:contains|startsWith|endsWith|indexOf|lastIndexOf|split|replaceAll|replaceFirst|removeAll)\(\s*@K',
    )) {
      return recvIsString ? 'String' : (recvIsCollection ? recvElem : 'int');
    }
    if (has(r'\[\s*@K\s*\]') && recvBase.startsWith('Map<'))
      return splitTop(recvBase.substring(4, recvBase.length - 1)).first;
    // Fallback: same type as the receiver, without nullability.
    return recvType != null ? _stripNull(recvType) : 'int';
  }

  final List<HoleSpec> params = <HoleSpec>[];
  final bool usesNow =
      RegExp(r'\.now\(\)').hasMatch(pattern) ||
      RegExp(r'\.now\(\)').hasMatch(repl);
  for (final String k in ordered) {
    if (binders.contains(k) || nameHoles.contains(k) || enumKeys.contains(k))
      continue;
    String type;
    if (funcHoles.containsKey(k)) {
      final String? ht = hints.types[k];
      final String elem = recvIsCollection
          ? recvElem
          : (recvBase.startsWith('Map<') ? 'int' : 'int');
      if (ht != null && parseFunctionType(ht) != null) {
        type = ht;
      } else if (RegExp(r'\+\s*\$' + k + r'\b|\$' + k + r'\s*\+')
          .hasMatch(pattern)) {
        type = 'num Function($elem)';
      } else if (RegExp(r'\)\s*\.\s*(?:whereNotNull|where\()')
              .hasMatch(pattern) ||
          RegExp(r'!= null').hasMatch(pattern)) {
        type = '$elem? Function($elem)';
      } else {
        type = 'int Function($elem)';
      }
    } else {
      type = types[k] ?? hints.types[k] ?? inferType(k);
    }
    final List<String>? lits = enumKeys.isNotEmpty && _eT(type) == 'String'
        ? <String>[
            ...(type.endsWith('?') ? <String>['null'] : <String>[]),
            "'alpha'",
            "'ALPHA'",
            "'Gamma'",
            "'gamma'",
            "'delta'",
            "'beta'",
            "''",
            "'zzz'",
          ]
        : samplesFor(type, receiver: k == recvKey);
    if (lits == null)
      return SynthesisResult.unsupported(
        'no sampler for type "$type" (hole \$$k)',
      );
    List<String> use = List<String>.of(lits);
    if (usesNow && _eT(type) == 'DateTime') {
      use = <String>[
        ...(type.endsWith('?') ? <String>['null'] : <String>[]),
        ..._nowDates,
        ...use.where((String x) => x != 'null').take(8),
      ];
    }
    params.add(HoleSpec(k, type, use, List<String>.of(use)));
  }
  if (params.isEmpty)
    return const SynthesisResult.unsupported('no samplable holes');
  // Thin the largest sample list until the cross product fits.
  int product() =>
      params.fold<int>(1, (int a, HoleSpec h) => a * h.literals.length);
  final List<List<String>> lits = params
      .map((HoleSpec h) => h.literals)
      .toList();
  final List<List<String>> labs = params.map((HoleSpec h) => h.labels).toList();
  while (product() > maxCombinations) {
    int big = 0;
    for (int i = 1; i < lits.length; i++) {
      if (lits[i].length > lits[big].length) big = i;
    }
    if (lits[big].length <= 2) break;
    _thin(lits[big], labs[big]);
  }

  // Dart has no unparenthesised lambda parameters: `$2 => ...` becomes `(b2) => ...`.
  String bare(String s) => s.replaceAllMapped(
    RegExp(r'(?<![\w$)])\$([1-9A-F])\s*=>'),
    (Match m) => '(\$${m.group(1)}) =>',
  );
  String subst(String s) => bare(s).replaceAllMapped(_holeRe, (Match m) {
    final String k = m.group(1)!;
    if (binders.contains(k)) return 'b$k';
    if (nameHoles.contains(k)) return 'length';
    if (enumKeys.contains(k)) return '_VerifyEnum';
    if (funcHoles.containsKey(k))
      return 'h$k(${funcHoles[k]!.map((String b) => 'b$b').join(', ')})';
    return 'h$k';
  });

  final String trimmed = pattern.trim();
  final bool statement =
      trimmed.endsWith(';') ||
      trimmed.startsWith('if ') ||
      trimmed.startsWith('if(');
  if (statement && recvKey == null)
    return const SynthesisResult.unsupported(
      'statement template without receiver',
    );
  return SynthesisResult.ok(
    Synthesis(
      params: params,
      original: subst(trimmed),
      replacement: subst(repl.trim()),
      statement: statement,
      resultVariable: statement ? 'h$recvKey' : null,
      target: hints.member,
      preamble: enumKeys.isEmpty
          ? null
          : 'enum _VerifyEnum { alpha, beta, Gamma, delta }',
    ),
  );
}
