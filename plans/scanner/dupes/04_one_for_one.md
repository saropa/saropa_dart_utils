# 04 - One-for-one replacement: assurance ladder and parameter optimisation

Scope: a `dupes` cluster (`clones/clone_models.dart: CloneCluster` + `UtilSuggestion`, built by
`clones/anti_unifier.dart: suggestUtil`) becomes a shared function. Today anti-unification is purely
token-positional (holes = token positions that differ, one param per distinct value-tuple, type from
literal kind, free locals become `dynamic` params) and `verify/`+`wow/equivalence.dart` only test
*catalog* rewrites on samples. Nothing yet proves a *cluster* extraction. This note defines how to
earn a label. Honest rule: a label is the MIN over all layers that ran; a layer that could not run
caps the label, never raises it. `fix` may auto-apply only PROVEN and VERIFIED (plus TESTED with
`--allow-tested`); REVIEW is shown as a diff only; UNSAFE is reported, no edits emitted.

## 1. Labels and the evidence each earns
| Label | Meaning | Minimum evidence (all must hold, per occurrence) |
|---|---|---|
| PROVEN | Same program modulo renaming and calling convention | L1 round-trip hash equal AND L2 clean AND L3 finds no hazard AND no dynamic/`late`/dart:mirrors/part-file hazards |
| VERIFIED | Equivalent by checked reasoning plus resolved types | L2 clean AND L3 clean-or-benign (see below) AND (L1 equal after *documented* rewrites such as null-promotion shims) |
| TESTED | No known difference; behaviour agrees on evidence | L2 clean, L3 has only "benign-unknown" items, AND (L4 differential pass >= N cases incl. exceptions/mutation OR L5 affected tests green with changed lines covered) |
| REVIEW | Plausible, human must judge | L2 clean but L1 differs or L3 has a "may differ" item, or L4/L5 unavailable |
| UNSAFE | Known or likely behaviour change | any L2 new error/warning of semantic kind, L3 hard hazard, L4 mismatch, L5 newly failing test |

"Benign-unknown": effect not analysable but no evidence of effect (e.g. call to unresolved
method). It caps at TESTED, never above. Every finding carries `fix.assurance` (label) and
`fix.evidence` (list of `{layer, result, detail}`), mapped to existing `fix.safety`
(PROVEN/VERIFIED -> `safe`, TESTED/REVIEW -> `review`, UNSAFE -> `unsafe`) so `fix_runner.dart`
and `apply_verification.dart` keep working; "never upgrade" semantics are preserved (min-merge).

## 2. Layers
### L1 inline-and-normalise round trip (syntactic proof)
Per occurrence O_i with call `f(a_1..a_n)`: take the synthesized function, substitute actual
arguments for formals, splice the body in place of the call, then canonicalise both sides and
compare hashes. Canonicalisation reuses `normalize/` (locals -> `$0..` by first use, strip
`final/var/type`, parens, trailing commas, `this.`) plus: `return e;` tail <-> expression,
`a != null` ordering, block-with-single-stmt unwrapping. Argument substitution is only legal when
the arg is (a) a literal/const, (b) a simple identifier not assigned inside the body, or (c) used
exactly once and in evaluation-order-preserving position; otherwise introduce `final $tK = arg;`
temporaries in original arg order (this encodes evaluation order explicitly) and compare against
O_i with the same temporaries *only if* L3 says order is irrelevant; else mark L1 "inconclusive".
Equal hash => the extraction is a pure refactoring (inline/extract is semantics-preserving when
no L3 hazard exists). L1 is proof of *syntactic* equivalence only; L3 supplies the side conditions
(variable capture, `this`, control flow). Differing hash -> not PROVEN; record first diverging
token for the message (often a hole the unifier missed).

### L2 resolved type-check
Apply the rewrite to an in-memory overlay (analyzer `OverlayResourceProvider`, resolved
`AnalysisContext` of the real package so imports/extensions/null-safety resolve). Diagnostics set D
= errors+warnings of rewritten files minus those of the pristine files (match by code+message
after offset remapping, not line). Any new diagnostic => at best REVIEW; `argument_type_not_assignable`,
`undefined_*`, `invalid_assignment`, `unnecessary_null_comparison`, `dead_code`,
`unused_result` => UNSAFE (types or reachability changed). Also compare resolved static types of
each replaced expression/return before and after (`staticType` equality or subtype) - catches
`int`->`num` widening and `dynamic` params (the unifier's fallback type) that silence errors.
Lints are advisory, not gating.

### L3 effect and context analysis (on the original region, resolved AST)
Compute per occurrence a summary `{reads, writes, captured, throws, awaits, calls, order}`:
- Free variables: reads -> must be parameters; writes to a captured local/outer variable ->
  needs out-param/return value: UNSAFE unless the single written var becomes the return value
  and all occurrences use it the same way (then VERIFIED candidate).
- Field/global/static writes, `this`/`super`/implicit-this member use, `late` init, `final`
  assignment: moving to a top-level function loses `this` (-> make it extension/method or UNSAFE),
  `super.` is never movable.
- I/O, `await`, `yield`, `return` inside non-tail position, `break/continue/labels` leaving the
  region, `rethrow`, `try` spanning the cut: control flow escaping the region => UNSAFE
  (unless return/break are the region's final statement and all occurrences agree).
- Evaluation order and short-circuit: hoisting `a() && b()` operands into arguments evaluates
  both eagerly: UNSAFE unless operands are pure (resolved: const, local read, getter of final
  field, known-pure util). `x ?? y`, `?.`, `cond ? a : b`, `??=` likewise must be lazy -> pass a
  closure or keep in body. Arguments `f(g(), h())` keep left-to-right order only if every arg
  expression is passed through in original textual order.
- Closures: a closure capturing a loop/loop-body variable or mutable local changes meaning
  when moved (per-iteration binding in `for-in`, shared in C-style `for`); capturing a variable
  that is later mutated -> UNSAFE; capturing only final/effectively-final values -> ok.
- Null-safety flow: promotion of a local/field/param by an earlier check (`if (x != null)`) is
  lost inside the function if `x` becomes a nullable param. Fix: param type = promoted type when
  all call sites are promoted at the call (verified via resolved `promotedType` at the call
  site), else keep the check inside; L2 catches the residue. `late`/non-promotable fields are
  passed by value (read once) - flagged because the value could change mid-region.
- Exceptions: same throw sites -> same types; extraction adds a frame (stack trace differs; note,
  not hazard unless code inspects `StackTrace`). `async` function: return type `Future`, callers
  must `await`; a sync region in an `async` caller stays sync.
- Generics/type args: infer or pass explicitly; mismatch caught by L2 but noted.
- Identity/mutation: passing a collection and mutating it is fine (reference); `const` literal in
  one occurrence and a fresh list in another are NOT equal under mutation/identical() -> hole of
  kind "const-ness" = REVIEW.

### L4 differential testing
Generate a harness (extend `verify/harness.dart` + `verify/samples.dart`, which already do
per-type edge samples and compare value, runtime type, thrown type): per occurrence emit
`original_i(args)` (the region lifted verbatim into a probe function with the *same* free vars as
parameters - only legal when L3 shows no escaping control flow) and `replacement(args)`.
Inputs: type-driven samples (null, empty, whitespace, unicode, NaN, +-inf, int bounds, empty/one/
dup lists, maps) + the **actual argument values seen at the other occurrences** (hole values are
real data) + seeded random (fixed seed, N=200, shrinking on failure). Compare: return value
(deep equality), exception runtime type (and message class), mutation of every argument and
captured object (deep snapshot before/after, `identical` for returned aliases), call-order trace
via recording fakes for injected callbacks. Passing marks TESTED only; a mismatch => UNSAFE with
the minimal counterexample in `evidence`. Batch all cases in one `dart` process.

### L5 project tests as oracle
Map changed files -> tests via import graph (`test/**` importing changed libs, transitively) and
optionally `dart test --coverage` lcov: require every changed line range covered by >=1 selected
test, else evidence is "uncovered" (cap REVIEW for that occurrence). Run selected tests on the
pristine tree (baseline, record pre-existing failures, rerun twice to flag flakes) and on the
rewritten overlay copy/worktree; newly failing (not flaky) => UNSAFE. Green + covered => TESTED
(never above, tests are not proofs). Time-boxed; timeout => no evidence, not green.

### L6 git safety
Precondition: clean tree (or stash refusal). One commit per cluster on branch
`saropa-scan/dupes-<ts>`, message lists label + evidence summary; the rewrite for cluster k is
verified on top of k-1 (clusters can overlap - re-run L1/L2 after each application, skip the
cluster if its occurrences moved). Rollback = `git revert` of that commit, plus the existing
`fix/journal.dart` undo for non-git use. Never commit with failing L2/L5; tag UNSAFE as report-only.

## 3. Pseudocode: round-trip verifier
```
Verdict roundTrip(Cluster c, Suggestion s, Project p):
  fn = parseFunction(s.source)                      // synthesized util, resolved in overlay
  worst = PROVEN
  for occ in c.blocks:
    call = s.callSiteFor(occ)                       // callee + actual args as source text
    hz   = effects(occ)                             // layer 3 summary on ORIGINAL region
    if hz.hard: return UNSAFE(occ, hz.hard)
    inlined = inline(fn, call.args):
       bind formals->args: literal/const or unassigned ident -> textual subst
                           else single-use & order-safe -> subst, else temp `final $t = arg`
       if fn has `return e;` as tail  -> expression form; else statements spliced
       rename fn's locals alpha-fresh to avoid capture of occ's names (hygienic)
    a = canon(inlined)                              // normalize/: locals -> $n, strip types, parens
    b = canon(occ.source)
    if a.hash == b.hash:               continue     // syntactic equality modulo renaming
    if modEquiv(a, b, rules):          worst = min(worst, VERIFIED); continue
       // rules: tail-return<->expr, temp-inline of pure single-use, ==null order,
       //        promotion shim; each rule logged in evidence
    worst = min(worst, REVIEW); evidence += firstDivergence(a, b)
  if hz.benignUnknown: worst = min(worst, TESTED_CAP)
  return worst
```
Soundness: rewrite rules in `modEquiv` must each be proven-semantics-preserving under stated
side conditions (purity from L3); an unknown rule never ships. canon() must be the SAME function
used by the clone detector, or hash drift would give false PROVEN - add a golden test.

## 4. Parameter optimisation
Start from anti-unifier holes (one per differing token position, grouped by value-tuple) and
post-process on the *occurrence x hole value matrix* V (rows=occurrences, cols=holes):
1. Drop constant columns: all rows equal -> inline into body (not a param). Also holes whose
   differing tokens are only comments/formatting (already normalised away).
2. Merge co-varying columns: same partition of occurrences (bijection of values, e.g. `'a'`/`'A'`
   style pairs or `x` and `x.length`) -> one param when one value is a *syntactic function* of
   the other across all rows; else keep (merging needs a derivation expression in the body, adds
   cost). Equal-partition columns whose values are textually identical already merge (unifier does).
3. Derivable params: col j derivable from i if exists f in a small DSL {identity, `.length`,
   `.toLowerCase()`, `+k`, `toString()`, getter of i's type} with f(V[r][i]) = V[r][j] for all r
   (type-checked in L2). Drop j, call `f` inside the body. Only when DSL f is total and pure.
4. Free-variable inputs vs holes: a local read in the region is a param; if it is the
   *same variable across occurrences* it is still a param (differing scopes), but if it is a
   top-level/static const identical in all, inline it (dependency instead of param).
5. Booleans: a hole whose values are only `true/false` (or two mutually exclusive branches) is
   a flag param - penalised heavily. Prefer (a) two thin wrappers over one private core,
   (b) split if a flag guards the whole body, (c) strategy callback only when branches differ in
   >3 stmts. Max 1 flag param, else cluster is REVIEW "split recommended".
6. Callback holes: differing sub-expressions that reference region locals become lambda params
   `T Function(A)` (anti-unification of expressions with free vars); evaluation count/order is an
   L3 check (callback called 0/1/n times must match original).
7. Types: LUB over actual arg static types (resolved, not literal kind - replaces `dynamic`
   fallback); nullable iff any occurrence null; generic `<T>` if all occurrences share a
   type-variable relationship; never emit `dynamic` for a PROVEN/VERIFIED label.
8. Defaults: if one value covers >= max(60%, 2 occurrences) of a column and the col is not
   required for correctness, make it an optional named param with that default; rows equal to the
   default drop the argument at the call site. Required positional for the first <=2
   params, named for the rest, always named for bool/num literals.
9. Order: by first appearance in the body, then by type stability; receivers first
   (candidate for extension method when column 1 is the dominant receiver type in all rows).
10. Names: per column take the identifier each call site passes (majority vote of arg variable
   names after stripping `_`/numbers), else dominant identifier in the body adjacent to the hole
   (`_hintName` today), else role from type (`value`, `count`); resolve clashes with `uniq`,
   reject reserved words; names never reused with a different meaning inside the body (hygiene).
Objective (minimise): `J = 3*P + 5*F + 2*C + 1.5*D + 0.5*Pn + 4*Dyn - 0.4*S*(N-1) + 6*Risk`
where P=params after steps 1-4, F=bool flags, C=callback params, D=derivation-expression
nodes in body, Pn=optional params, Dyn=dynamic/Object params, S=statements saved per
occurrence, N=occurrences, Risk=1 if label<=REVIEW. Search is tiny (merge/drop choices are
independent per column) - greedy with an exhaustive pass over <=10 candidate columns. Reject the
cluster when J > 0 (extraction costs more than it saves) or P > 5.

## 5. Failure modes (each must map to a label cap)
Partial-cluster mismatch (one occurrence needs different semantics: split cluster, label per
occurrence, apply only the proven subset); type widening/`dynamic`; lost promotion; eager vs lazy
operand; escaping `return/break/await`; `this`/`super`/private member access across libraries
(`_x` from another file, `part` files); captured mutable/loop variables; shadowing when splicing;
generics/extension receivers resolved differently from imports; operator/`==` overloads and
`const`-ness/identity; `async`/`Future` colour change; side-effecting getters; stack-trace/`assert`
dependence; reflection/serialisation by symbol name; annotations (`@override`, `@visibleForTesting`)
on moved code; conditional imports (`dart.library.*`) giving different resolution per platform;
generated code (`*.g.dart`) - never edit; stale offsets after earlier cluster edits; name
collision with an existing top-level symbol; flaky or slow tests read as green; coverage lcov
absent; hash collision (compare canonical text, not only the hash).

## 6. Test plan (`tool/scanner/test/dupes_one_for_one/`)
Golden fixtures (each a cluster dir with `expected.json` label+evidence):
- PROVEN: three identical-modulo-rename helpers; same with 1 literal hole.
- VERIFIED: tail-return vs expression body; pure single-use temp; promoted local passed.
- UNSAFE: eager `a() && b()` with side-effecting `b`; writes captured outer var; `await` inside;
  `this` field mutation; closure over C-style loop variable; `continue` escaping; widening
  `int`->`num` changing an `is int` branch; const vs mutable list.
- Param tests: constant column inlined; co-varying merge; derivable `.length` dropped; majority
  default; boolean-flag cluster yields wrapper suggestion; naming from call-site identifiers.
- Property tests: random AST generator -> extract -> round trip must be PROVEN or lower, never
  higher than L4 truth (oracle: differential run on generated inputs); mutation test: flip one
  operator in one occurrence, require label != PROVEN.
- Min-merge test: a layer reporting "unavailable" can never raise a label; unknown layer = cap.
- L2: overlay produces zero new diagnostics for good fixtures, named code for bad ones.
- L5: sample project with 1 flaky test (flake detector) and 1 uncovered changed line.
- L6: git temp repo - one commit per cluster, dirty tree refused, revert restores byte-equal tree.
- Calibration (run in CI weekly): on this repo's `lib/`, sample 50 clusters, hand-grade, report
  precision of PROVEN/VERIFIED (target 100% - any wrong one is a P0 bug) and recall of TESTED.
Status: design only; nothing here is implemented or run.
