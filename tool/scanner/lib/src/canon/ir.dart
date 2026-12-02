/// Canonicalisation IR: a small immutable tree built from the analyzer AST.
///
/// Node kinds (field `k`) and kid layout (see convert.dart / printer.dart):
/// ```
/// tok     leaf, [t]                   seq     generic concatenation
/// id      [s]=name, [ty]=='L' local   lit     [s]=lexeme, [ty]=int|double|bool|null|String
/// bin     [s]=op  (l, r)              not     (x)
/// un      [s]=op  (x) prefix          post    [s]=op (x) postfix
/// cond    (c, a, b)                   assign  [s]=op (l, r)
/// throw   (x)                         paren   (x) only inside generic seqs
/// prop    [s]='.'|'?.'|'..' (target|none, nameTok)
/// inv     [s]=op (target|none, nameTok, args)    args  (a*)    named [s]=label (x)
/// list    [s]='const'|'' (elems*)     spread  [s]='...'|'...?' (x)
/// efor    (declTok, iterable, body)   eif     (c, then[, else])
/// fn      [s]='async'|'' (params, body: expr or block)
/// params  (param*)   param [s]=name   block (stmt*)
/// expr    (e)   decl [s]=''|const|late (nameTok[, init])   ret ([e])
/// if      (c, thenBlock[, else block|if])   foreach [s]='await'|'' (declTok, iterable, body)
/// jump    [s]=break|continue   try (generic)
/// none    placeholder for an absent target
/// ```
library;

/// Token classes.
const int kPunct = 0;
const int kIdent = 1;
const int kInt = 2;
const int kDouble = 3;
const int kStr = 4;

/// One printed token with its origin range in the original source.
class PTok {
  const PTok(
    this.lex,
    this.kind,
    this.off,
    this.end, {
    this.decl = false,
    this.label = false,
    this.member = false,
  });

  final String lex;
  final int kind;
  final int off;
  final int end;

  /// A local/param declaration name.
  final bool decl;

  /// A named-argument / statement label (never renamed).
  final bool label;

  /// The declared name of the member being canonicalised.
  final bool member;

  PTok at(int o, int e) =>
      PTok(lex, kind, o, e, decl: decl, label: label, member: member);
}

/// IR node. `fired` / `dMask` are the OR of rule bits fired in the subtree
/// (all / detection-only), maintained by the engine.
class N {
  N(
    this.k, {
    this.s = '',
    this.kids = const <N>[],
    this.t,
    this.ty = '',
    this.ta = const <PTok>[],
    this.off = 0,
    this.end = 0,
    this.fired = 0,
    this.dMask = 0,
  });

  final String k;
  final String s;
  final List<N> kids;
  final PTok? t;
  final String ty;

  /// Explicit type-argument tokens of `inv` / `list` (printed, ignored by rules).
  final List<PTok> ta;
  final int off;
  final int end;
  final int fired;
  final int dMask;

  String? _key;
  String? _shape;

  /// Structural key (identifier names included, rule bits excluded).
  String get key => _key ??= _mk(false);

  /// Name-independent key for locals (used for operand ordering).
  String get shape => _shape ??= _mk(true);

  String _mk(bool shape) {
    final b = StringBuffer()
      ..write(k)
      ..write(shape && k == 'id' && ty == 'L' ? r'$' : s);
    if (t != null)
      b
        ..write('#')
        ..write(t!.lex);
    for (final x in ta) {
      b.write('<${x.lex}');
    }
    if (ty.isNotEmpty && !(shape && k == 'id'))
      b
        ..write('~')
        ..write(ty);
    if (kids.isNotEmpty) {
      b.write('(');
      for (final c in kids) {
        b
          ..write(shape ? c.shape : c.key)
          ..write(',');
      }
      b.write(')');
    }
    return b.toString();
  }

  N copy({
    String? s,
    List<N>? kids,
    String? ty,
    int? fired,
    int? dMask,
    String? k,
  }) =>
      N(
        k ?? this.k,
        s: s ?? this.s,
        kids: kids ?? this.kids,
        t: t,
        ty: ty ?? this.ty,
        ta: ta,
        off: off,
        end: end,
        fired: fired ?? this.fired,
        dMask: dMask ?? this.dMask,
      );

  /// New node of kind [k] with the origin range of `this`.
  N mk(String k, List<N> kids, {String s = '', String ty = '', PTok? t}) =>
      N(k, s: s, kids: kids, t: t, ty: ty, off: off, end: end);

  /// Synthetic token leaf with this node's origin.
  N tk(String lex, {int kind = kPunct}) =>
      N('tok', t: PTok(lex, kind, off, end), off: off, end: end);

  /// Synthetic identifier reference.
  N idn(String name, {bool local = false}) =>
      N('id', s: name, ty: local ? 'L' : '', off: off, end: end);

  /// Synthetic literal.
  N lit(String lexeme, String type) =>
      N('lit', s: lexeme, ty: type, off: off, end: end);

  @override
  String toString() => key;
}

/// Strips `paren` wrappers.
N u(N n) => n.k == 'paren' ? u(n.kids[0]) : n;
