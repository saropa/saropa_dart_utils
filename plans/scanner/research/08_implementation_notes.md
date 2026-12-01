# 08 implementation notes: canonicalisation layer (CL0..CL2)

Code: `tool/scanner/lib/src/canon/` (engine, rules, IR, printer), adapters in `lib/src/normalize/normalize.dart`
(`NormalizeOptions(canon: CanonLevel.cl1, typeMode:, extensions:)`) and `lib/src/clones/block_normalizer.dart`
(`blockNormalizerFor(level)` / `CanonBlockNormalizer`). Tests: `test/canon/`. Rule order was re-prioritised by the measured
frequencies in `unified/04_beyond_renaming.md`; rules that fire on ~0 sampled bodies were deferred.

## What shipped
- `CanonLevel` cl0..cl4. CL0 = untouched legacy path (default; `normalizeSource` and `DefaultBlockNormalizer` byte-identical,
  existing tests pass). CL3/CL4 are stubs that apply the CL2 rule set (`isStub`). `cacheKey('A1')` gives `CL2/A1` so the
  level composes with the exact/struct (A-level) hashes: hash = H(CLn(AST) then Am(tokens)).
- Pipeline per function: analyzer AST (unresolved `parseString`) -> small IR (`N`) -> bottom-up rewrite to a capped fixpoint
  (4 passes, per-node step guard, `capHits` must stay 0) -> printer -> flat tokens -> `NormToken` / `CanonToken`.
  Source is never rewritten; tokens keep monotone original offsets (synthetic tokens sit one char after the previous token
  inside their origin node), so the block extractor's offset windows still work.
- Structural normalisation (not rules, CL1+): parens re-derived from precedence, single-statement bodies braced, `=>` bodies
  become `{ return e; }`, lambdas `(x){return e;}` -> arrow, `new`, `this.`, `final/var/late`, trailing commas dropped.
- Rules are data (`Rule{id, name, cls R|D, typed, level, kinds, negativeTwin, apply}` in `rules.dart`); bit = `1 << id`.
  Every IR node ORs the fired bits and D bits of its subtree (`N.fired`, `N.dMask`); a rewrite may downgrade itself to D per
  instance (`Rewrite.d`). Result: `CanonResult.fired/dMask/replaceable`; every `NormToken` of a canonicalised function carries
  `canonFired` / `canonD`. A cluster is replaceable only if no member has `canonD != 0`.
- Typed vs syntactic split: rules marked `typed` run only with a PROVEN type fact (`TypeMode.declared`: explicit annotations of
  params/locals + literals; `TypeMode.resolved`: plus a caller-supplied resolver; `TypeMode.none` disables them). Unknown
  types never fire (no "guess and tag D"). Default is `declared`.

| id | rule | class | typed | level |
|---|---|---|---|---|
| 0 | lit_left: `null != a` -> `a != null` | R | no | 1 |
| 1 | coalesce: `x != null ? x : d`, `if/else return` -> `x ?? d` | R | no | 1 |
| 2 | null_aware: `x == null ? null : x.m()` -> `x?.m()` (x identifier) | R | no | 1 |
| 3 | null_or_empty: `x == null \|\| x.isEmpty` -> `x?.isEmpty ?? true` (+ `&&` dual) | R (D on Iterable) | yes | 1 |
| 4 | empty_pred: `!x.isEmpty`, `x.length > 0 / != 0 / >= 1 / == 0 / < 1` | R (D on Iterable) | yes | 1 |
| 5 | bool_ret: `c ? true : false` -> `c` | R | no | 1 |
| 6 | fold_bool: `!!x`, `x == true`, `true && x`, `if(true)` cond, int literal folding | R | no (`==true` needs bool proof) | 1 |
| 7 | cond_lower: `if (c) return a; [else] return b;` -> `return c ? a : b;` | R | no | 1 |
| 8 | cond_orient: `!c ? a : b`, `x != null ? a : b` | R | no | 1 |
| 9 | nnf: `!(a&&b)`, `!(a\|\|b)`, `!(a==b)`, `!(x<y)` only for proven ints | R | no | 1 |
| 10 | nested_if: `if(a){if(b){s}}` -> `if(a&&b){s}` | R | no | 1 |
| 11 | lambda_arrow | R | no | 1 |
| 12 | copy_list: `List.of(x)`, typed `x.toList()` -> `[...x]`; `List.from(x)` | R / D | typed (not List.of) | 1 |
| 13 | ext_static: `Ext.m(x,a)` -> `x.m(a)` for known extensions (file-local + supplied) | R | yes | 1 |
| 14 | fold_if (block): constant `if` | R | no | 1 |
| 22 | dead_code: statements after return/throw/break/continue | R | no | 1 |
| 15 | temp_ret: `final t = e; return t;` | R | no | 2 |
| 16/17 | any_all loop -> `.any`/`.every`; `!s.any(f)` -> `s.every(!f)` | R | no | 2 |
| 18 | collect_hof: typed `s.where(p).map(f).toList()` -> `[for (x in s) if (p) f]` | R | yes | 2 |
| 19 | collect_loop: `r=[]; for(..) r.add(f); return r;` -> same collection-for | D unless s,p,f pure | no | 2 |
| 20/21 | comm_sort / rel_flip on proven numeric, pure operands (literal right; `>` -> `<`) | R | yes | 2 |

Deferred (listed in `deferredRules`, with reason): Concat (interp / `+` / join), Fold, switch lowering, cascade, `Future.then`,
`return await`, lazy chains, LICM, PDG reorder, CL4 items. Measured frequencies in 04 are 0-2% for these.

## Caveat handling (negative twins in `test/canon/canon_test.dart`)
Lazy `where/map` without `toList` does not become a collection-for; `toList(growable: false)` untouched; `reduce` never unified
with a loop accumulate; String/List `+` never reordered; `!(x<y)` untouched for double/num/unknown (NaN); `&&`/`||` never
reordered and impure numeric operands never reordered; unknown-receiver `length` is not `isNotEmpty`; `x == true` on `bool?`
untouched; null-aware needs an identifier receiver; temp used twice stays; Iterable emptiness and impure loop-collect and
`List.from` fire as D (not replaceable).

## Tests
`canon_test.dart`: 18 CL1 and 10 CL2 golden pairs (equal hash at CLn, different at CL(n-1)), 17 negative twins, safety-class
and adapter tests. `canon_property_test.dart`: 400 fixed-seed random programs per level (seed 20260101; a 4000-program run with
another seed was also clean) check idempotence (2nd run fires nothing), confluence (3 shuffled rule orders give the same key),
cap hits 0; every 2nd file of repo `lib/` (748 members) idempotent + confluent at CL2; each rule alone is idempotent.
The confluence test found and fixed one real non-confluence (dead code after `if (true) return`; now the `dead_code` rule).

## Measurements (this machine is shared and noisy; best of 15 interleaved runs, repo `lib/`, 479 files, 1.5 MB)
- `normalizeSource` (parse + token pass): CL0 130 ms, CL1 219 ms (+68%), CL2 230 ms (+77%). NOT within the <30% target: the
  canon pass is a second AST walk over a pass that was already cheap; canon cost is roughly conv 40 + engine 25 + info 15 +
  print/adapter 20 ms.
- `extractFile` (parse + normalise + hash all blocks, i.e. the clone front end): CL0 197 ms, CL1 259 ms (+32%), CL2 262 ms (+33%).
- Full CloneRunner scoring run on the bench corpus (1225 files): detect 5.3 s CL0 vs 6.3 s CL1 / 6.7 s CL2 (about +20%).
- Fixpoint cap hits: 0 on the repo, saropa_lints and saropa_drift_advisor (8496 functions).

## Measured recall (bench: `bench/bin/inject.dart --seed 3 --per-op 12`, 298 injections, 29 decoys; minStatements 6, minOccurrences 2,
similarity 0.85; CloneRunner with the canon normalizer in a private copy via an env switch; cells ~12 samples, differences under
about 20 points per cell are noise)
The stock operator set (incl. `loop_to_foreach`, `wrap_if`, `reorder_*`) contains no idiom twins, so I added five idiom operators in
the private copy only (`idiom_null` `??`/`?.` as ternaries, `idiom_empty` isEmpty as length compare, `idiom_demorgan`,
`idiom_boolret`, `idiom_cond`; 9/12/12/1/1 injections).

| | CL0 | CL1 | CL2 |
|---|---|---|---|
| found, all 298 | 118 (39.6%) | 125 (41.9%) | 125 (41.9%) |
| found+partial | 179 | 180 | 180 |
| T4 (58) found | 23 | 32 | 32 |
| idiom_null found | 3/9 | 6/9 | 6/9 |
| idiom_demorgan found | 8/12 | 11/12 | 11/12 |
| idiom_empty found | 5/12 | 7/12 | 7/12 |
| T1+T2+T3 found (240) | 95 | 93 | 93 |
| decoy false positives | 0/29 | 0/29 | 0/29 |
| loop_to_foreach, wrap_if, reorder_* | unchanged | unchanged | unchanged |

Reading: gains exist only where the benchmark plants an idiom twin that a CL1 rule covers (the gain is the operator set I added,
so it says the rules work, not how much real code benefits). CL2 shows no delta because no operator plants a Collect/Any/All twin
and the sampled units (>= 10 statements) hold almost no such loops; rule fire counts on the three source trees are in the
table above (any_all 109, collect_hof 36, collect_loop 3). T1-T3 lose about 2 findings (exact/reformat/change_types noise
cells): the detector's interest gate (`_isInteresting` token diversity) is calibrated for the legacy stream and canonical streams
have slightly fewer distinct token kinds; the detector owner should re-tune gates after canonicalisation (as 08 section 6 notes).
No recall figure is claimed beyond these measurements.

## Integration notes for other agents
- Anti-unifier: `suggestUtil` slices source by token offsets and crashed (RangeError) on canonical tokens, because rewritten
  tokens are not 1:1 with source text. Skip template generation when `NormToken.canonFired != 0` (or `canonD != 0` for the
  replaceable decision); the private bench copy wrapped it in try/catch.
- Clone detector: pass `normalizer: blockNormalizerFor(level)` to `extractFile` (default stays CL0). Stats: `CanonBlockNormalizer.fireCounts/capHits/fallbacks`.
- Library matching: use `normalizeSource(src, options: NormalizeOptions(canon: CanonLevel.cl1, extensions: <the util extensions>))`
  on both util bodies and project code; locals are renamed `$n`, member name `$fn`, statement spans are recomputed from the
  canonical stream. Typed rules need declared parameter types (util bodies have them); supply `extensions` so `Ext.m(x)` unifies.
- Known limits: unresolved parse means typed facts come from annotations only; purity is syntactic (property reads assumed
  getter-pure); `dead_code` also drops unreachable statements, so hash windows by statement count can differ from source counts.
