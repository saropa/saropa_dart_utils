# 08 Semantic (Type-4) clones and canonical forms

Scope: a CANONICALISATION layer between parser and hasher (`normalize/` -> `hash/` -> `clones/`).
Naming: abstraction levels in dupes/03 are **A0..A3** (A0 exact, A1 alpha-rename, A2 literals collapsed,
A3 names/types -> ID). The new knob is **canonicalisation level CL0..CL4**. Effective config = (CLn, Am);
hash key = H(CLn(AST) then Am(tokens)). CL runs on the AST (needs types/scopes), A runs on tokens.

## 1. Principle: rewrite rules as a confluent, terminating system
- Each rule is a pure `Node -> Node?` rewrite over the analyzer AST (resolved unit, so static types are
  known). Apply bottom-up to fixpoint with a cap (<=4 passes). Rules must be oriented (one direction
  only), so the system terminates; test confluence with a property test (random rule order, same result).
- Every rule carries a **safety class**: `D` = detection only (may change observable behaviour in corner
  cases; report "similar, verify"), `R` = replacement-safe (behaviour-preserving incl. laziness, order,
  exceptions, null semantics; the "replace with one shared helper" guarantee may use it). A cluster
  is "replaceable" only if every rule fired on any member is class R. Store fired-rule bitset per block.
- Canonicalise the hash view only; never rewrite source. Keep original offsets for reporting.

## 2. Technique catalogue (implement / caveats / class)
| # | Idiom collapse | Implement on analyzer AST | Caveats | Class |
|---|---|---|---|---|
| 1 | `for` accumulate vs `map/where/fold/reduce` vs collection-for | Lower ALL to a loop IR: `Gen(src, filter*, map*) -> Sink(list/sum/any/first)`. `.where(p).map(f).toList()`, `[for (x in s) if (p) f(x)]`, and `for{ if(p) out.add(f(x)) }` all become `Collect(src,p,f)` | `map/where` are LAZY: if result is not materialised (`toList`/`length`/iterated once) side effects/exceptions occur at a different time or repeatedly. `reduce` throws on empty, `fold` does not. | D (R only if sink materialises once and f,p pure) |
| 2 | if/else vs ternary vs `??` / `?.` | Normalise to `Cond(c,a,b)`; `x != null ? x : d` -> `x ?? d`; `x == null ? null : x.m()` -> `x?.m()` | Only when `x` is a local/final (no getter re-evaluation, no side effects); promoted-type differences; `??` on non-null type is dead code | R if x is simple identifier |
| 3 | early return vs nested else | Invert guard: `if(c){return a;} rest` <-> `if(c) return a; else rest`; canonical = else-less guard clauses; flatten trailing `else` after `return/throw/continue` | None semantically; watch `finally`/`defer`-like try blocks | R |
| 4 | `!x.isEmpty` / `x.isNotEmpty` / `x.length > 0` / `x.length != 0` / `x.length >= 1` | Table of predicate canon: map to `NonEmpty(x)`; `x == null \|\| x.isEmpty` -> `IsNullOrEmpty(x)`; `x != null && x.isNotEmpty` -> `!IsNullOrEmpty` | `Iterable.length` is O(n) and may consume lazy/generator iterables; String `isEmpty` same; custom classes may define unrelated `length` -> require SDK receiver type | R for List/String/Map/Set; D for Iterable |
| 5 | string interp vs `+` vs `join`/`StringBuffer`/`+=` | Lower to `Concat([parts])` (flatten nested `+`, interpolation segments, adjacent literals folded); `join(sep)` of a literal list -> Concat with sep; loop `+=`/`sb.write` -> `Concat*` over Gen | `+` with non-String is compile error so types are aligned; `toString()` implicit in interpolation vs explicit; join on lazy iterable; `StringBuffer` aliasing | R for fixed arity; D for loop forms |
| 6 | switch stmt vs switch expr vs map lookup | Lower to `Match(scrut,[(pat,guard,body)])`; `Map<K,V>{...}[k] ?? d` (const literal map) -> Match with default | Fallthrough/`break` handling; pattern exhaustiveness; map builds eagerly, evaluates all values (side effects); non-const keys | stmt<->expr R; map D |
| 7 | commutative/associative ordering | Flatten n-ary `+ * & \| ^ && \|\| == !=` after type check: sort operands by canonical hash only if static types are `num/int/bool/double`-only; never for String `+`, List `+`, or user operators | `&&`/`\|\|` short-circuit: reorder only if operands pure & non-throwing; double `+` is not associative (rounding): sort commutative pairs only, don't re-associate doubles; int overflow is wrap-free on VM but differs on web | R for `+`,`*` on int pair & pure operands; else D |
| 8 | double negation / De Morgan | `!!a`->`a`; `!(a&&b)` -> `!a \|\| !b` push-negation-down to NNF; `!(a==b)`->`a!=b`; `!(a<b)` -> `a>=b` NOT valid for double/NaN | NaN breaks comparison negation; user-defined `==`; short-circuit order preserved by De Morgan (fine) | R except relational with double (D) |
| 9 | cascade vs sequential | `a..b()..c()` -> `{t=a; t.b(); t.c(); t}` canonical sequential form with synthetic temp | Cascade on `?..`; receiver evaluated once (cascade) vs repeated (expression) — only collapse when receiver is a simple identifier | R |
| 10 | null-aware spread / list copies | `[...?x]` -> `x==null?[]:[...x]`; `List.of(x)`, `[...x]`, `x.toList()`, `List.from(x)` -> `Copy(x)` | `List.from` is dynamic-typed (runtime cast), `toList(growable:false)`, `unmodifiable`; `Set/Map` variants distinct kinds | R for same growable-ness |
| 11 | `await` / `Future.then` vs async-await | Desugar `f().then((v){...})` -> `final v = await f(); ...` (and `catchError`/`whenComplete` -> try/catch/finally); drop redundant `await` before `return` ONLY when not inside `try`; `async` + `return await x` == `return x` unless try | `then` callback errors/zone semantics; `then` returns Future without suspending caller; unawaited futures; `FutureOr` | D (R for simple linear chains) |
| 12 | extension-method vs static call | Resolve element: `Ext.m(x, a)` <-> `x.m(a)` -> `Call(elem, [x,a])` keyed by resolved `ExecutableElement` (use `staticElement`/`element`) | Null receiver: extension on `T?` vs `T`; implicit `this`; dispatch is static so safe | R |
| 13 | single-use temp inline / extraction | SSA-lite: `final t = e; use(t)` with exactly one use, no intervening writes/calls to anything `e` reads, and no use inside a loop/closure -> substitute. Canonical = fully inlined for pure `e`; keep temp when multi-use | Evaluation order of side effects; closures capturing; late/lazy init; `e` throwing earlier | R if e pure and adjacent; D otherwise |
| 14 | loop-invariant code motion | Hoist pure exprs with no deps on loop vars/assigned vars into pre-header (canonical = hoisted) | Cost no, semantics yes: hoisted expr may throw when loop body would not execute (zero iterations) | D |
| 15 | independent statement reorder | PDG-lite per block: nodes = statements; edges = RAW/WAR/WAW on locals/fields (name+resolved element), control edges, and an "effect barrier" edge between any two statements that call non-pure code, `await`, or touch same field. Canonical order = topological sort with tie-break by statement hash | Aliasing (two refs same object) -> treat any method call on mutable receivers as touching that receiver's whole object graph; `await` is a barrier; exceptions order | D (R only for pure local-only statements) |
| 16 | constant folding | Fold literal arithmetic, `const` fields, string-literal concat, `a ? true : false`->`a`, `x == true`->`x`, `if(true)`; evaluate via analyzer `computeConstantValue()` | Platform ints (web vs VM); double formatting | R |

## 3. Beyond tree rewrites
**PDG hashing (GPLAG / Duplix).** Build per-function PDG (data + control deps; reuse #15 graph, add
control edges to enclosing `if/loop` predicates). Hash = Weisfeiler-Lehman refinement: label(v)=H(kind(v),
sorted labels of preds/succs) for k=2..3 rounds; function sketch = MinHash of node labels (feeds the existing
bucket/LSH tier in dupes/03). Duplix-style = maximal isomorphic slice search via k-hop slices from each
sink (return/side-effect) - cheap variant: hash each backward slice of every return/call and index it; two
functions sharing >=60% of slice hashes are Type-4 candidates. Recall gain high on reorder/temp/inline
variants (techniques 13,15) but PDG is only as good as alias handling; cost O(V+E) per function plus
resolved-AST (not just parsed AST) -> needs analyzer element model already used by `block_extractor`.
Prune: functions < 8 PDG nodes skipped (noise, see dupes/06).

**Behavioural fingerprints (test-based clone detection).** For functions proven *pure* (no field writes,
no I/O, no `DateTime.now/Random/print`, no `await`, params only of primitive/List/Map/String types, callees
all pure or whitelisted SDK), generate N=32 inputs (edge-biased: 0,1,-1,empty,null where nullable, unicode,
large; seeded PRNG), run, hash (output, exception-type) tuples -> fingerprint. Equal fingerprint = Type-4
candidate (a very strong signal when also size>=threshold; cross-check with different seeds to reject
trivial `return 0` functions: require output entropy >= 2 distinct values). Pure detection: transitive
effect analysis over the call graph (conservative: unknown callee => impure; precomputed whitelist of SDK
pure members `String.*`, `List.map`, `num.*`). Execution: generate a harness file per batch, run with
`dart run` in an **isolate-per-batch with timeout (500 ms/function), memory cap, no network/FS** (separate
process, `Isolate.run` + kill; container if untrusted). Risks: generics, closures as params (skip), static
state (impure), side-effect-free-but-slow. Cost is HIGH (compile + run), recall gain narrow (small numeric/
string utils, which is exactly this repo's `lib/` shape), so make it opt-in `--behavioural` and cache by
source hash. Only ever a candidate generator + "evidence" badge, never the replacement guarantee (finite
tests are not proofs); pair with a generated differential test the user can run.

**Symbolic normalisation.** For pure arithmetic/boolean/string-concat expressions only: convert to a
polynomial / NNF / sorted-sum-of-products normal form (e.g. `a*2 + a` -> `3*a`; `!(a&&!b)` ->
`!a||b`); BDD for boolean predicates <= 8 atoms. Strict limit: int and bool only (doubles non-associative).
Cheap (use `package:analyzer` constant evaluator + ~200 LOC), rare payoff; do after #7/#8.

## 4. Canonicalisation level knob (CL)
| CL | Contents | Safety | Fires |
|---|---|---|---|
| CL0 | none (current) | R | - |
| CL1 | local syntactic: 2,3,4,5(fixed arity),8,9,10,12,16, `a==true`, `!x.isEmpty` | all R | cheap, default |
| CL2 | + 1 (eager collect forms), 6, 7, 13 (adjacent pure), 11 (linear) | R/D mix, tagged | default for "similar" mode |
| CL3 | + 1 (lazy), 14, 15 PDG-lite reorder, 5 loop forms, 11 full | D | "find me everything" |
| CL4 | + WL-PDG sketch, symbolic, behavioural fingerprint (opt-in) | D / evidence | research mode |
Compose with A-level: UX shows two sliders; default (CL1, A1) ~ today + idiom tolerance; "ignore identifier
names" (A3) + CL2 is the sweet spot. Ties to dupes/03 S-scores: CL changes the token stream so S is
recomputed per (CL,A) graph, cache key (CL,A); max 3 graphs lazily as in 03. Replacement guarantee
(dupes/04) is offered only if `firedRules & D == 0`; otherwise label "equivalent-looking; verify".

## 5. Twelve Dart before/after (canonical form on right)
1. `var r=<int>[]; for(final x in xs){ if(x>0) r.add(x*2);}` == `[for(final x in xs) if(x>0) x*2]` == `xs.where((x)=>x>0).map((x)=>x*2).toList()` -> `Collect(xs, x>0, x*2)`.
2. `int s=0; for(final x in xs){s+=x;}` == `xs.fold(0,(a,b)=>a+b)` -> `Fold(xs,0,+)` (`reduce` differs on empty: D).
3. `if(n!=null){return n;}else{return 0;}` == `return n ?? 0;`
4. `if(s==null) return null; return s.trim();` == `return s?.trim();`
5. `if(!ok){ x(); }else{ y(); return;}` early-return/else-less guard: `if(ok){y();return;} x();`
6. `!list.isEmpty && list.length>0` -> `NonEmpty(list)`; `s==null||s.isEmpty` == `s?.isEmpty ?? true` -> `IsNullOrEmpty(s)`.
7. `'Hi ' + name + '!'` == `'Hi $name!'` == `['Hi ',name,'!'].join()` -> `Concat('Hi ',name,'!')`.
8. `switch(c){case 1: return 'a'; case 2: return 'b'; default: return 'z';}` == `switch(c){1=>'a',2=>'b',_=>'z'}` == `const {1:'a',2:'b'}[c] ?? 'z'` -> `Match`.
9. `b+a` vs `a+b` (both `int`, pure) -> sorted operands; `String` `a+b` NOT reordered.
10. `!(a && !b)` == `!a || b`; `!(x<y)` -> `x>=y` only for int.
11. `final sb=StringBuffer(); for(..) sb.write(x); return sb.toString();` == `xs.join()` == loop `s+=x` -> `Concat*(xs)`.
12. `f().then((v){ use(v); })` == `final v = await f(); use(v);`; `DateX.fmt(d)` == `d.fmt()`; `r=List.of(x)`==`[...x]`==`x.toList()` -> `Copy(x)`.
Plus: `final t=a.b(); return t;` -> `return a.b();`; `x..a()..b()` == `x.a(); x.b();` (simple x).

## 6. Rollout, recall vs cost (estimates; validate on corpus)
| Rank | Work | Recall gain (Type-4 pairs) | Cost |
|---|---|---|---|
| 1 | CL1 rules 2,3,4,8,16,12 (~400 LOC, local, R) | +10-15% | very low, ~5% runtime |
| 2 | 5, 9, 10, 6 stmt/expr lowering | +8-12% | low |
| 3 | 1 loop IR (eager forms) + 7 | +10-15% (biggest idiom family in Dart) | medium |
| 4 | 13 inline + 11 async desugar | +5% | medium (needs use-counting, purity oracle) |
| 5 | purity oracle (shared by 1,7,13,14,15,behavioural) | enabler | medium; build once, cache |
| 6 | PDG-lite 15 + WL sketch | +10% on larger bodies | high, needs resolved AST |
| 7 | behavioural fingerprints | +3-5% but highest precision on utils | high; opt-in |
| 8 | symbolic | +1% | low-medium |
Note recall is also gated by noise: more canonicalisation = more collisions of trivial blocks; keep
dupes/06 min-size gates applied AFTER canonicalisation (size shrinks as idioms collapse).

## 7. Unit-test strategy
- Golden pairs: `test/canon/<rule>_{a,b}.dart.txt` (both variants must hash equal at CLn, differ at CL(n-1));
  and **negative twins** per caveat (lazy iterable not materialised, String `+` swapped, double `!(x<y)`,
  `reduce` vs `fold`, side-effecting operand reorder) that must NOT collapse (or collapse tagged D).
- Per-rule metamorphic test: apply rule to every function in a sample corpus (this repo's `lib/`), assert
  canonical(canonical(x)) == canonical(x) (idempotence) and rule order permutation invariance (confluence).
- Behavioural oracle test: for pure sample functions run original and rewritten source on 100 random inputs
  and assert equal outputs: validates class-R claims empirically (also used to validate rewrites with
  the replacement guarantee).
- Safety-class test: assert every rule declares `safety`, and cluster `replaceable` is false when any D
  rule fired. Snapshot rule-fire stats on a corpus to detect regressions (a rule suddenly firing 10x).
- Performance guard: CL level adds <15% wall time at CL2 on 5k-file corpus; fixpoint cap hit-count == 0.
