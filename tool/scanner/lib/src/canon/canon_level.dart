/// Canonicalisation level knob (plans/scanner/research/08_semantic_canonicalisation.md s4).
///
/// CL is orthogonal to the literal/identifier abstraction levels (A0..A3,
/// `exact` vs `struct` hashes): the effective configuration is (CLn, Am) and
/// the hash key is H(CLn(AST) then Am(tokens)). [CanonLevel.cacheKey] gives
/// the combined key so callers can cache one graph per (CL, A) pair.
library;

/// Canonicalisation level.
enum CanonLevel {
  /// No canonicalisation: today's token stream, hashes and baselines.
  cl0,

  /// Local syntactic idioms (all rules replacement-safe when types allow):
  /// null/literal orientation, De Morgan / double negation, emptiness
  /// predicates, ternary / `??` / `?.` / if-return, guard clauses, fixed
  /// arity string concat, cascades, list copies, extension call form,
  /// constant folding, braces and expression-body normalisation.
  cl1,

  /// CL1 plus eager loop IR (Collect / Fold / join), switch lowering,
  /// commutative operand ordering, single-use temp inlining, linear
  /// `Future.then` to async/await. Rules are tagged R or D.
  cl2,

  /// STUB (behaves as CL2): lazy Iterable chains, LICM, PDG-lite reorder,
  /// loop concat forms beyond CL2, full then/catchError desugar.
  cl3,

  /// STUB (behaves as CL2): WL-PDG sketch, symbolic normal form, behavioural
  /// fingerprints (opt-in research mode).
  cl4;

  /// Numeric level 0..4.
  int get n => index;

  /// Level whose rules are actually implemented (CL3/CL4 are stubs).
  CanonLevel get effective => index > 2 ? CanonLevel.cl2 : this;

  /// True for CL3/CL4, which currently apply only the CL2 rule set.
  bool get isStub => index > 2;

  /// Cache key combining this level with an abstraction level label such as
  /// `A1` (see dupes/03): `CL2/A1`.
  String cacheKey(String abstraction) => '${name.toUpperCase()}/$abstraction';

  /// Parses `cl0..cl4`, `0..4` (case-insensitive); null when unknown.
  static CanonLevel? parse(String? s) {
    if (s == null) return null;
    final t = s.trim().toLowerCase().replaceFirst('cl', '');
    final i = int.tryParse(t);
    if (i == null || i < 0 || i > 4) return null;
    return CanonLevel.values[i];
  }
}
