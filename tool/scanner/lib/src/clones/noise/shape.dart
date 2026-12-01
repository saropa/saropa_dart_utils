/// Token-level shape metrics used by the data-table and declarative filters.
library;

import '../block_normalizer.dart';

const Set<String> _control = <String>{
  'if',
  'for',
  'while',
  'switch',
  'catch',
  'case',
  'do',
  '&&',
  '||',
  '?',
  '??',
  'try',
  'else',
  'break',
  'continue',
  'throw',
  'rethrow',
  'yield',
};

final RegExp _punct = RegExp(r'^[^A-Za-z0-9_$<]+$');

bool _isUpperId(String exact) =>
    exact.length > 4 &&
    exact.startsWith('id:') &&
    exact.codeUnitAt(3) >= 65 &&
    exact.codeUnitAt(3) <= 90;

/// Counts over a token range.
class Shape {
  Shape(
    this.total,
    this.words,
    this.literals,
    this.ctorCalls,
    this.namedArgs,
    this.constRefs,
    this.control,
    this.calls,
  );

  /// All tokens / tokens that are not pure punctuation.
  final int total;
  final int words;
  final int literals;

  /// `Capitalized(` or `Capitalized.named(` constructor-style calls.
  final int ctorCalls;

  /// `name:` argument labels.
  final int namedArgs;

  /// `Capitalized.member` constant references (`Colors.red`, `Icons.add`).
  final int constRefs;

  /// Control-flow tokens (branches, loops, logical operators, throws).
  final int control;

  /// Distinct lower-case callee names.
  final int calls;

  double get literalRatio => words == 0 ? 0 : literals / words;

  /// Share of tokens that only describe data / a widget tree.
  double get declarativeRatio => words == 0
      ? 0
      : (literals + ctorCalls * 2 + namedArgs + constRefs) / words;

  static Shape of(List<NormToken> toks, int start, int end) {
    var words = 0, lit = 0, ctor = 0, named = 0, cref = 0, cf = 0;
    final callees = <String>{};
    for (var i = start; i < end; i++) {
      final t = toks[i];
      if (_punct.hasMatch(t.struct)) continue;
      words++;
      if (t.litKind != null) {
        lit++;
        continue;
      }
      if (_control.contains(t.exact)) cf++;
      if (!t.exact.startsWith('id:') || t.local != null) continue;
      final nx = i + 1 < end ? toks[i + 1].exact : '';
      final pv = i > start ? toks[i - 1].exact : '';
      if (nx == ':' && (pv == '(' || pv == ',')) {
        named++;
      } else if (_isUpperId(t.exact)) {
        if (nx == '(') {
          ctor++;
        } else if (nx == '.') {
          final n2 = i + 3 < end ? toks[i + 3].exact : '';
          if (n2 == '(' && i + 2 < end && !_isUpperId(toks[i + 2].exact)) {
            ctor++;
          } else {
            cref++;
          }
        }
      } else if (nx == '(' && pv != '.') {
        callees.add(t.exact);
      } else if (nx == '(') {
        callees.add(t.exact);
      }
    }
    return Shape(
      end - start,
      words,
      lit,
      ctor,
      named,
      cref,
      cf,
      callees.length,
    );
  }
}
