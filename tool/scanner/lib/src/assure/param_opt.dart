/// Parameter minimisation for cluster extraction (doc 04 section 4), as a
/// pure function over the occurrence x hole value matrix.
library;

/// One hole column: the source text of the differing expression per occurrence.
class HoleColumn {
  const HoleColumn(this.name, this.values, {this.type});
  final String name;
  final String? type;
  final List<String> values;
}

/// How a column ended up in the plan.
enum ColumnFate { kept, inlined, merged, derived }

class ColumnDecision {
  const ColumnDecision(
    this.column,
    this.fate, {
    this.into,
    this.expression,
    this.value,
  });
  final int column;
  final ColumnFate fate;

  /// Column merged into / derived from.
  final int? into;

  /// For derived: body expression template, `{}` standing for the source param.
  final String? expression;

  /// For inlined: the constant text.
  final String? value;
}

class KeptParam {
  const KeptParam(
    this.column,
    this.name,
    this.type, {
    this.defaultValue,
    this.isFlag = false,
    this.isCallback = false,
    this.isDynamic = false,
  });
  final int column;
  final String name;
  final String? type;
  final String? defaultValue;
  final bool isFlag;
  final bool isCallback;
  final bool isDynamic;
  bool get optional => defaultValue != null;
}

class ParamPlan {
  ParamPlan(
    this.decisions,
    this.params,
    this.notes,
    this.cost,
    this.rejectReason,
    this.argsPerRow,
    this.derivationNodes,
  );
  final List<ColumnDecision> decisions;
  final List<KeptParam> params;
  final List<String> notes;

  /// Objective J (lower is better); extraction rejected when > 0.
  final double cost;
  final String? rejectReason;

  /// Per occurrence: call-site argument texts for [params] (defaults omitted as null).
  final List<List<String?>> argsPerRow;
  final int derivationNodes;
  bool get rejected => rejectReason != null;
}

final RegExp _strLit = RegExp(r'''^(?:'([^'\\$]*)'|"([^"\\$]*)")$''');
final RegExp _intLit = RegExp(r'^-?\d+$');

String? _str(String v) {
  final RegExpMatch? m = _strLit.firstMatch(v.trim());
  return m == null ? null : (m.group(1) ?? m.group(2));
}

String _q(String s) => "'$s'";

/// Small total-and-pure derivation DSL: returns `{}`-template when column
/// [to] can be derived from [from] on every row.
String? deriveExpression(List<String> from, List<String> to) {
  if (from.length != to.length || from.isEmpty) return null;
  bool all(bool Function(String a, String b) f) {
    for (var i = 0; i < from.length; i++) {
      if (!f(from[i].trim(), to[i].trim())) return false;
    }
    return true;
  }

  if (all(
    (String a, String b) =>
        _str(a) != null &&
        _intLit.hasMatch(b) &&
        // tryParse: _intLit already matched, but an out-of-range literal must
        // make the rule not apply (-1 never equals a length) instead of throwing.
        _str(a)!.length == (int.tryParse(b) ?? -1),
  ))
    return '{}.length';
  if (all(
    (String a, String b) =>
        _str(a) != null &&
        _str(b) != null &&
        _str(a)!.toLowerCase() == _str(b)!,
  ))
    return '{}.toLowerCase()';
  if (all(
    (String a, String b) =>
        _str(a) != null &&
        _str(b) != null &&
        _str(a)!.toUpperCase() == _str(b)!,
  ))
    return '{}.toUpperCase()';
  if (all((String a, String b) => _intLit.hasMatch(a) && _intLit.hasMatch(b))) {
    // tryParse: _intLit matched, but an out-of-range literal must skip the
    // offset rule (null => no suggestion) instead of throwing.
    final int? t0 = int.tryParse(to[0].trim());
    final int? f0 = int.tryParse(from[0].trim());
    final int? k = (t0 == null || f0 == null) ? null : t0 - f0;
    if (k != null &&
        k != 0 &&
        all((String a, String b) {
          final int? ia = int.tryParse(a);
          final int? ib = int.tryParse(b);
          // An unparseable pair cannot confirm a constant offset.
          return ia != null && ib != null && ib - ia == k;
        }))
      return k > 0 ? '{} + $k' : '{} - ${-k}';
  }
  if (all(
    (String a, String b) =>
        (_intLit.hasMatch(a) || a == 'true' || a == 'false') && b == _q(a),
  ))
    return '{}.toString()';
  return null;
}

bool _isFlagCol(List<String> v) =>
    v.every((String s) => s.trim() == 'true' || s.trim() == 'false') &&
    v.toSet().length > 1;

bool _isCallback(List<String> v) => v.any(
  (String s) =>
      s.contains('=>') ||
      RegExp(r'^\(?[A-Za-z_$][\w$, ]*\)?\s*\{').hasMatch(s.trim()),
);

/// Plans parameters for [columns] (all with the same number of rows).
///
/// [statementsSaved] = S, [riskReview] = the label is REVIEW or worse.
ParamPlan optimizeParams(
  List<HoleColumn> columns, {
  int statementsSaved = 1,
  bool riskReview = false,
}) {
  final int n = columns.isEmpty ? 0 : columns.first.values.length;
  final List<ColumnDecision> decisions = <ColumnDecision>[];
  final List<String> notes = <String>[];
  final List<int> kept = <int>[];
  var derivNodes = 0;
  final Map<int, String> derivedExpr = <int, String>{};

  // 1 + 2: constant columns, then identical columns.
  for (var j = 0; j < columns.length; j++) {
    final List<String> v = columns[j].values;
    if (v.toSet().length <= 1 && v.isNotEmpty) {
      decisions.add(ColumnDecision(j, ColumnFate.inlined, value: v.first));
      notes.add(
        '`${columns[j].name}` is constant (${v.first}): inline into the body',
      );
      continue;
    }
    int? twin;
    for (final int k in kept) {
      if (_sameList(columns[k].values, v)) {
        twin = k;
        break;
      }
    }
    if (twin != null) {
      decisions.add(ColumnDecision(j, ColumnFate.merged, into: twin));
      notes.add(
        '`${columns[j].name}` co-varies identically with `${columns[twin].name}`: merged',
      );
      continue;
    }
    kept.add(j);
  }
  // 3: derivable columns (from a kept column that is not itself derived).
  final List<int> roots = List<int>.of(kept);
  for (final int j in kept) {
    if (!roots.contains(j)) continue;
    for (final int i in roots) {
      if (i == j) continue;
      final String? e = deriveExpression(columns[i].values, columns[j].values);
      if (e != null) {
        decisions.add(
          ColumnDecision(j, ColumnFate.derived, into: i, expression: e),
        );
        derivedExpr[j] = e;
        derivNodes++;
        notes.add(
          '`${columns[j].name}` = ${e.replaceAll('{}', columns[i].name)}: derived, not a parameter',
        );
        roots.remove(j);
        break;
      }
    }
  }
  // 8 + flags + callbacks + types.
  final List<KeptParam> params = <KeptParam>[];
  var flags = 0;
  var callbacks = 0;
  var optionals = 0;
  var dyn = 0;
  final Set<String> used = <String>{};
  for (final int j in roots) {
    final HoleColumn c = columns[j];
    final bool flag = _isFlagCol(c.values);
    final bool cb = _isCallback(c.values);
    if (flag) flags++;
    if (cb) callbacks++;
    String? def;
    if (!flag) {
      final Map<String, int> freq = <String, int>{};
      for (final String s in c.values) {
        freq[s] = (freq[s] ?? 0) + 1;
      }
      final MapEntry<String, int> top = freq.entries.reduce(
        (MapEntry<String, int> a, MapEntry<String, int> b) =>
            a.value >= b.value ? a : b,
      );
      final int need = (0.6 * n).ceil() > 2 ? (0.6 * n).ceil() : 2;
      if (top.value >= need && freq.length > 1) {
        def = top.key;
        optionals++;
        notes.add(
          '`${c.name}` defaults to ${top.key} (${top.value}/$n occurrences): call sites drop the argument',
        );
      }
    }
    final bool isDyn =
        c.type == null || c.type == 'dynamic' || c.type == 'Object';
    if (isDyn) dyn++;
    var name = c.name;
    var k = 2;
    while (!used.add(name)) {
      name = '${c.name}${k++}';
    }
    params.add(
      KeptParam(
        j,
        name,
        c.type,
        defaultValue: def,
        isFlag: flag,
        isCallback: cb,
        isDynamic: isDyn,
      ),
    );
  }
  if (flags > 0)
    notes.add(
      'boolean flag parameter(s): prefer two thin wrappers over one private core',
    );

  final int p = params.length;
  final double s = statementsSaved.toDouble();
  final double j =
      3 * p +
      5 * flags +
      2 * callbacks +
      1.5 * derivNodes +
      0.5 * optionals +
      4 * dyn -
      0.4 * s * (n > 0 ? n - 1 : 0) +
      (riskReview ? 6 : 0);
  String? reject;
  if (flags > 1) {
    reject = 'more than one flag parameter: REVIEW, split recommended';
  } else if (p > 5) {
    reject = 'more than 5 parameters after minimisation';
  } else if (j > 0) {
    reject =
        'extraction costs more than it saves (J=${j.toStringAsFixed(1)} > 0)';
  }
  final List<List<String?>> rows = <List<String?>>[
    for (var r = 0; r < n; r++)
      <String?>[
        for (final KeptParam kp in params)
          columns[kp.column].values[r] == kp.defaultValue
              ? null
              : columns[kp.column].values[r],
      ],
  ];
  return ParamPlan(decisions, params, notes, j, reject, rows, derivNodes);
}

bool _sameList(List<String> a, List<String> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
