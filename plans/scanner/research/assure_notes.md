# Assurance ladder: implementation notes

Implemented in `tool/scanner/lib/src/assure/` (see WIRING.md there). Decisions and limits:

* **Labels**: `combine()` is the single merge rule. L2 must have run for anything above REVIEW. L1 passed (PROVEN/VERIFIED)
  gives the label directly (min with hazard caps); otherwise a passing L4 or covered-green L5 lifts to TESTED at most.
  Hazard severities: note -> VERIFIED cap, unknown -> TESTED cap, review -> REVIEW, hard -> UNSAFE.
* **L1** works on unresolved ASTs: util body inlined with parameter substitution (parens by precedence), body locals renamed
  when they collide with free identifiers of the actuals (hygiene), implicit `this` rewritten to the receiver.
  Impure argument used more than once -> temp required -> L1 inconclusive + `double-eval` hazard (REVIEW). Impure argument in a
  lazy position of the body -> `eager-vs-lazy` (UNSAFE). Comparison uses the shared normaliser, but literals are compared from
  the raw slice (the normaliser abstracts non-significant literals in some views; abstraction would give false PROVEN).
  Rewrite rules (VERIFIED): R1 tail return, R2 single-statement block, R3 `!(a==b)` <-> `a!=b`, R4 pure single-use temp inline.
* **L2** uses an OverlayResourceProvider over the real package; new errors/warnings are matched by code+message (multiset).
  Semantic codes (`undefined_*`, `argument_type_not_assignable`, `invalid_assignment`, `dead_code`, ...) -> UNSAFE, others REVIEW.
  Static type of the replaced expression is compared: widened/dynamic -> UNSAFE, narrowed -> note, otherwise REVIEW.
* **L3** is syntactic plus resolved facts when L2 resolved the file (late fields, implicit this, nullable declared type for
  promotion loss). Without a resolved unit an `unresolved` unknown hazard caps TESTED.
* **L4** default runner lifts expression original/replacement into probe functions over free variables (types from
  `freeVarTypes`), samples from `verify/samples.dart`, <=200 combos, compares value + runtime type + thrown type, via
  `runSandboxed`. Statement-level originals, mutation snapshots and call-order traces are not probed (skipped, no raise).
* **L5** default runner selects tests by import/basename/enclosing symbol, copies the project to a temp dir, runs baseline twice
  (flake detection) then rewritten, `dart test -r json`, timeouts. "Covered" is approximated by symbol reference, not lcov.
* **Not done**: multi-statement util splicing (L1 inconclusive), cross-occurrence cluster splitting, L6 git handling (provenance),
  property/random-AST tests, calibration run on lib/.
