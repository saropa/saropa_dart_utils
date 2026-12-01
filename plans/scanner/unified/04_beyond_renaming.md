# 04 Beyond renaming: canonical forms for "same logic, different spelling" (level L4)

Status: research, verified against sources 2026-12-01. Builds on `research/08_semantic_canonicalisation.md` (call it "08").
Evidence tags: **[S]** = from a source listed in section 9; **[K]** = from memory, not re-verified; **[M]** = measured here.
Fetch caveat: arxiv.org and llvm.org were NOT reachable by WebFetch (network allowlist), so primary papers were read only as search-result abstracts/snippets, not in full. Claims that need the full text are marked [K].

## 1. Verdict (read this first)
- Adopt **oriented, terminating rewriting to normal form, applied per Merkle node (hash-consed)**. Do NOT build an e-graph for v1.
- Dart idiom rules are *structural lowerings* (several surface forms -> one IR node), not algebraic search problems; each   has an obvious canonical side, so no cost model or extraction is needed. E-graphs pay off when the best form is unknown.
- **[M] The measured payoff is smaller and different from 08's guesses.** The "different shape, same logic" families   (loop vs fold vs collection-for) touch at most ~18-22% of function bodies; null-handling and emptiness idioms are far more   common (30-40%) and are cheap local rules. Order the work by measured frequency, not by 08's ranking (section 6).
- 08 needs two corrections: (a) its CL rules need resolved types, but ARCHITECTURE.md specifies `parseString` (unresolved).   Split rules into **syntactic (no types)** and **typed (resolved element/type)**; typed ones run only in resolved mode.   (b) 08's rank-3 "early return vs nested else" fires on 0 of 400 sampled bodies as else-after-exit [M]: demote it.

## 2. E-graphs and equality saturation vs oriented rewriting
**How it works.** An e-graph stores many equal terms at once: e-nodes grouped into e-classes by equality, with congruence maintained. *Equality saturation* applies all rewrite rules repeatedly, only ever *adding* equalities, until no new fact appears (or a budget is hit); a cost function then *extracts* one representative from the root class [S: Tate et al. POPL'09]. Tate's insight: because rules add equalities instead of overwriting, pass ordering stops mattering, and a global profitability heuristic picks the winner. They use PEGs (no intermediate variables) so rewrites cross block boundaries [S].
**egg** (Willsey et al., POPL'21) made this fast with *rebuilding* (defer invariant repair to phase boundaries) and *e-class analyses* (e.g. constant folding as a lattice per class); abstract claims up to 3000x speedups on three case studies [S].
**Herbie** (PLDI'15) improved float accuracy with a rewrite database and search; the e-graph (egg) arrived in its 2021 version [S: the 2015 paper itself does not use an e-graph]. **Cranelift** rebuilt its mid-end on *acyclic* e-graphs ("aegraphs"): nodes are immutable, an e-node may only reference earlier e-class ids, so rewrites fire eagerly instead of in saturating batches; GVN, LICM and rematerialisation happen during translation to/from the e-graph, and only pure operators live in the graph while effectful ops stay in the CFG skeleton [S]. Rules are written in **ISLE**, a statically typed term-rewriting DSL compiled to nested `match`es, with rule-overlap detection [S]. **Souper** (Sasnauskas et al.) is the opposite end: it *searches* for cheaper equivalents with CEGIS + an SMT solver; found ~7,900 optimisations while building LLVM, at 5-25x compile cost [S].

| Aspect | Oriented rewriting (to normal form) | E-graph + saturation + extraction |
|---|---|---|
| Hash of a unit | hash(normal form) | hash(extracted cheapest term of root class) |
| Termination | by construction if every rule strictly decreases a measure (size, then a fixed lexicographic order) | not guaranteed (assoc/comm blow up); needs node/iteration/time budget [S: Tate notes exponential growth] |
| Confluence | **required**, else two spellings end in different normal forms; test critical pairs + randomised rule order | not required: all rule orders reach the same saturated graph |
| Memory | O(tree) | can explode; budget-capped, and a capped graph hashes differently to a saturated one (non-determinism) |
| Canonical choice | implicit in rule orientation | explicit cost function; ties MUST be broken by a total order (e.g. structural hash) or hashes flap |
| Fit for Dart | structural lowering, null/emptiness tables, constant folding | commutative/associative algebra, search for best form |
Theory [S: Knuth-Bendix, Baader-Nipkow]: a terminating system is confluent iff all *critical pairs* join (critical pair lemma); Knuth-Bendix completion tries to add rules for unjoinable pairs, is a semi-decision procedure and may not terminate. For us the rule set is small and hand-written, so "check all critical pairs by a test that runs each rule pair on the overlap" is enough; no automated completion is needed.
**Tiny implementations (Dart).** Rewriting: `Node rewrite(Node n)` = rewrite children first (hash-consed, memoised by child hash), then loop `for (r in rules) { final m = r.apply(n); if (m != null) { n = rewrite(m); fired |= r.bit; } }` with a pass cap (4) and an assert that sizeOf(m) < sizeOf(n) or rank(m) < rank(n). ~150 LOC plus rules. Equality saturation in ~300 LOC: union-find over e-class ids, `Map<ENode, ClassId>` hashcons, `rebuild()` that re-canonicalises parents after merges, pattern matcher over e-nodes, `extract()` by bottom-up min cost with hash tie-break. It is feasible, but each Dart rule would still need the same safety (R/D) bookkeeping plus per-class fired-rule sets, which e-graphs make awkward (a class merges proofs from many rules).
Recommendation: oriented rewriting now; keep rule definitions as data (`lhs pattern -> rhs`, class, bit) so a later e-graph backend can reuse them for "research mode" D-class search (commutative/associative expansion of numeric expressions).

## 3. Compiler passes as normalisers (what to steal)
LLVM InstCombine is a canonicaliser first, optimiser second: its contributor guide says a **constant operand is always canonicalised to the right** of a commutative op [S], so tests need not cover the commuted form. A 2024 change removed part of the older *complexity-based* operand ordering because "more complex on the left" was not actually guaranteed for non-constants [S]; lesson: order commutative operands by a **stable structural hash**, not by an ad-hoc complexity heuristic. [K] other canonical choices in InstCombine: `icmp` normalised to `<`/`==` forms with swapped predicates, `x - C` to `x + (-C)`, `select` of constants to `zext`/`sext`, `!(a ^ b)` forms; [K] they exist so later patterns need only one spelling.
Mapping to Dart (each R only when its premises hold):
| Compiler pass | Dart analogue | Class |
|---|---|---|
| constant folding / const-prop | `computeConstantValue()`, `x == true`->`x`, `'a' 'b'` | R |
| copy propagation + single-use temp inlining | `final t = e; return t;` -> `return e;` | R if pure/adjacent |
| dead-code elimination | `if (false)`, unused locals, code after return | R (not D: no behaviour change) |
| algebraic simplification | `x + 0`, `x * 1`, `!!x`, `x ? true : false` | R (int/bool only) |
| canonical operand order | sort `+ * & \| ^ == !=` operands, constant right | R on int pair+pure; never String/List `+` |
| De Morgan / NNF | `!(a && b)` -> `!a \|\| !b` | R for bool; relational negation D on double (NaN) |
| value numbering / CSE | repeated pure subexpression -> shared node (comes free from hash-consing) | R if pure |
| loop normalisation (induction vars) | `for (i=0;i<n;i++)` over a List == `for-in` with index unused | D (index use) |
Cranelift's split is the right model: **only pure nodes get reordered/merged; effectful nodes keep program order**.

## 4. Dependence graphs and behavioural equivalence (beyond trees)
- **GPLAG** (Liu, Chen, Han, Yu; KDD'06) detects plagiarism with *program dependence graphs*, arguing PDGs survive statement   reordering and junk insertion that defeat token/text tools; a lossy statistical filter prunes subgraph-isomorphism checks [S].
- **WL hashing** (Shervashidze et al., JMLR'11): relabel each node with hash(own label, sorted neighbour labels), repeat k   rounds; feature extraction is linear in edges x rounds [S]. Use it to turn a PDG into a bag of labels -> MinHash sketch (08 sec.3).   [K] caveat: WL is incomplete (cannot distinguish some non-isomorphic regular graphs) so it is a *candidate* hash, never proof.
- **EQMiner** (Jiang & Su, ISSTA'09) groups code fragments by identical outputs on random inputs, inspired by randomised   polynomial identity testing; it scaled to the Linux kernel in days of parallel compute [S]. A Java re-implementation   (Deissenboeck et al.) reported considerably lower detection rates [S], and it samples fragments, so recall is limited.
- **DyCLINK / "Code Relatives"** (Su et al., FSE'16 - the ICSE'17 attribution in the brief is wrong) builds dynamic   instruction dependency graphs from traces and matches subgraphs with PageRank-style LinkSub; 422M subgraph matches in 43   minutes [S]. Needs full execution + instrumentation: out of scope for an analyzer-based scanner.
- **Cost/sandbox:** executing user code means compile + run per unit and arbitrary code execution. Mandatory: pure-function   oracle (no I/O, time, random, statics, async), separate process, wall+memory limits, no network/FS, opt-in flag, results   only as "evidence" badges. For this repo's `lib/` (small pure utils) it is the one place behavioural hashing pays; for   `saropa_lints` style code (AST visitors, analyzer APIs) it is useless [M: avg 1.5 statements, mostly visitor glue].
- Static PDG-lite stays D-class. Do after L4 tree rules; it is a different tier, not part of the L4 hash.

## 5. Type awareness and soundness
Why resolved types are required [K, plus S for laziness]:
- Commutativity only for `num`/`int`/`bool` operands: String `+` and List `+` are not commutative; user `operator+` is arbitrary;   `double +` is commutative but NOT associative (reorder pairs only; never re-associate chains).
- `isEmpty`/`isNotEmpty`/`length` equivalences hold for `String/List/Set/Map`; on `Iterable`, `length` can be O(n) and consume a   one-shot generator [K]. Custom classes may define unrelated `length`. Needs the receiver's static type.
- `map`/`where`/`expand` return **lazy** iterables: SDK docs say they iterate the source "every time the returned iterable is   iterated, and not before" and may skip elements not needed [S: dart sdk `iterable.dart`, api.flutter.dev]. So   `for{r.add(f(x))}` == `.map(f).toList()` only when the lazy result is materialised exactly once and `f`,`p` are pure.
- `x == null ? null : x.m()` -> `x?.m()` only if `x` is a local/final (a getter would be evaluated twice) and types promote alike.
- `reduce` throws on empty, `fold` does not: different observable behaviour -> D.
How Dart provides them: `package:analyzer` resolved units give `Expression.staticType`, `MethodInvocation.methodName.element`, `element.enclosingElement` (SDK vs user), and `computeConstantValue()`. Cost: resolution is the dominant scan cost; so run syntactic L4 rules always and typed rules only on files where a typed rule's syntactic pre-pattern matched (pre-filter).
**R vs D.** R = replacement-safe: preserves value, exceptions, evaluation order, laziness, null semantics for ALL inputs (the "extract one shared helper" guarantee may rely on it). D = detection-only: equal in the common case, report "similar, verify". Every rule declares its class and a bit; every Merkle node ORs the bits of rules fired in its subtree; a cluster is `replaceable` iff `firedBits & D == 0` for every member. Rules must come with negative twins (08 sec.7) that must NOT collapse.

## 6. Measured evidence [M]
Script: `/tmp/claude-0/-home-user-saropa-dart-utils/14bed94a-6c3c-51de-8f07-b9a85b4a63ba/scratchpad/count/bin/count.dart` (analyzer 7.7.1 `parseString`, unresolved AST; RecursiveAstVisitor; seed 42; reruns: `dart run bin/count.dart <root> 200`).
Sample: 200 random function/method bodies (non-empty) from `saropa_dart_utils/lib` (479 files, 1,924 bodies, avg 2.7 stmts) and `saropa_lints/lib` (696 files, 20,787 bodies, avg 1.5 stmts). Cell = % of sampled bodies containing >=1 instance. Heuristic AST matchers, not type-checked: indicative, +-3 points sampling error (n=200).
| Idiom family (canonical target) | utils % | lints % | Note |
|---|---|---|---|
| null tests `== null` / `!= null` (N3) | 16.0 | 15.5 | feeds `??`/`?.` rules |
| `if (x==null) ...` statement (N6) | 13.0 | 14.0 | `if null -> return/default` vs `??` |
| `??` already used (N1) / `?.` (N2) | 11.5 / 6.0 | 1.5 / 8.5 | both spellings coexist = collapse value |
| ternary (N4); ternary with null test (N5) | 18.5; 1.0 | 1.0; 0.5 | |
| emptiness: `isEmpty/isNotEmpty` (E1) / `length` cmp (E2) / `!x.isEmpty` (E3) | 10.5 / 8.5 / 0.5 | 6.5 / 3.0 / 0 | E1+E2 coexisting = clear rule |
| guard clause `if(c) return` (R2) | 42.0 | 23.5 | already canonical form |
| else after return/throw (R1) | **0** | **0** | rule never fires; drop from v1 |
| `if(c) return true/false` (B7); `?true:false` (B6) | 6.0; 0 | 4.5; 0 | -> `return c;` |
| `&&`/`\|\|` present (B2); `+`/`*` present (B3) | 27.0; 16.5 | 24.0; 0.5 | reorder candidates, only pure+typed |
| for-in loop (L0); accumulate `.add` (L1); `+=` (L2); early-return loop (L3) | 10.0; 3.5; 1.0; 0 | 10.5; 2.0; 0; 2.5 | loop-IR sources |
| `map/where/expand` (C1); `fold/reduce` (C2); `any/every/find` (C3) | 6.5; 2.5; 5.5 | 1.5; 0; 12.5 | HOF side |
| collection-for (C6); `toList/toSet` (C4); `List.of/from` (C5) | 3.5; 7.0; 0 | 0; 1.5; 0 | copy family needs types |
| string: interpolation (S4); `+` with literal (S3); `join` (S1); `sb.write` (S2) | 14.5; 0; 1.0; 2.0 | 4.0; 0.5; 0; 0 | string `+` is nearly absent: low value |
| switch expr (W2) / stmt (W1); cascade (X1); `Future.then` (A1) | 0.5/0; 2.0; 0 | 0; 0; 0 | negligible |
| temp-then-return (T1); `== true/false` (B1); `!!` (B5); De Morgan `!(..)` (B4) | 0 each | 0 each | none in sample |
**Coverage.** Bodies with at least one family from the nulls / emptiness / loop-HOF / bool-return / string groups: utils 127/200 = 63.5% (generous, includes any null test); lints 58/200 = 29%. The *loop-IR family* (C1+C2+C3+C6+L1+L2+L3) upper bound (sum, overlaps ignored): utils 45/200 = 22.5%, lints 37/200 = 18.5% [lints value is mostly `any/contains` = trivially canonical]. Those are bodies where a rule *could* fire, not bodies with a *duplicate*: duplicates need a second spelling elsewhere.
**Honest estimate of recall gain** [K, unmeasured; needs pair-level corpus labels, see research/13]: tree rules on null/emptiness/ bool-return move a few % of bodies into existing clusters; the loop IR matters mainly for `lib/`-style utils (~3-7% of bodies have a loop/HOF twin worth merging). 08's "+10-15% per tier" figures are NOT supported and should be removed until measured on a labelled pair corpus. Also: lints bodies are tiny (1.5 stmts), so size gates (dupes/06) will discard most of them regardless.

## 7. The 25 highest-value equivalences (ordered by measured frequency x safety)
Format `a == b == ... -> canonical` [class]. Syn = needs no types; Typ = needs resolved types.
1. `x != null ? x : d` == `x ?? d` == `if (x==null) return d; return x;` -> `Coalesce(x,d)` [R, Syn if x is identifier]
2. `x == null ? null : x.m()` == `x?.m()` == `if(x==null) return null; return x.m();` -> `NullAware(x,m)` [R if x local/final]
3. `x == null \|\| x.isEmpty` == `x?.isEmpty ?? true` == `!(x != null && x.isNotEmpty)` -> `IsNullOrEmpty(x)` [R Typ]
4. `x.isEmpty` == `x.length == 0` == `x.length < 1` == `!x.isNotEmpty` -> `Empty(x)` (and `NonEmpty`) [R List/String/Map/Set; D Iterable; Typ]
5. `if (c) return true; return false;` == `c ? true : false` == `return c;` -> `c` [R if c is bool-typed; Typ]
6. `x == true` / `x == false` / `!!x` / `if (true)` -> `x` / `!x` / constant fold [R, Syn; null-safe bool only]
7. `final t = e; return t;` -> `return e;` [R if adjacent]
8. `!(a && b)` == `!a \|\| !b` (push negation to NNF) [R bool; `!(x<y)`->`x>=y` D on double]
9. `[for (x in s) if (p) f(x)]` == `s.where(p).map(f).toList()` == loop with `r.add(f(x))` -> `Collect(s,p,f)` [R if materialised once + pure; else D]
10. `for(x in s) acc += x` == `s.fold(0,+)` == `s.sum` -> `Fold(s,0,+)` [D vs reduce; R if s non-lazy]
11. `for(x in s) if (p(x)) return true; return false;` == `s.any(p)` == `s.firstWhere(p, orElse: ()=>null) != null` -> `Any(s,p)` [R pure p]
12. `for(x in s) if (!p(x)) return false; return true;` == `s.every(p)` == `!s.any((x)=>!p(x))` -> `All(s,p)` [R pure p]
13. `s.where(p).isEmpty` == `!s.any(p)`; `s.where(p).length` == `s.count(p)` [D lazy]
14. `s.toList()` == `List.of(s)` == `[...s]` == `List.from(s)` (same growable-ness) -> `Copy(s)` [R Typ; List.from is dynamic-cast: D]
15. `'a' + n + 'b'` == `'a$n b'` == `['a',n,'b'].join()` -> `Concat(parts)` [R fixed arity; D loop forms]
16. `StringBuffer` loop write == `s += x` loop == `xs.join(sep)` -> `Join(xs,sep)` [D]
17. `a + b` vs `b + a` (int/num pair, pure) -> operands sorted by structural hash, constants right [R Typ]
18. `a && b` vs `b && a` (both pure, non-throwing) [D unless proven pure]
19. `switch` statement returning per case == switch expression == const `{k:v}[x] ?? d` -> `Match` [R stmt<->expr; map form D]
20. `if (c) { return a; } else { return b; }` == `return c ? a : b;` -> `Cond(c,a,b)` [R]
21. `Ext.m(x,a)` == `x.m(a)` (extension, static dispatch) -> `Call(element,[x,a])` [R Typ]
22. `x..a()..b()` == `x.a(); x.b();` (x simple local) -> sequential form [R]
23. `f().then((v){use(v);})` == `final v = await f(); use(v);` [D]
24. `return await f();` == `return f();` outside `try` [R, Typ]
25. `if (a) { if (b) { s } }` == `if (a && b) { s }` (no else) -> `If(a&&b,s)` [R]
Dropped from 08's list as low measured value: string `+` (S3 0.5%), `then` (0%), cascade/switch (<=2%), loop invariant motion.

## 8. Recommendation: first 12 rules and the L4 plug-in
**Technique:** oriented rewriting, one `Rule{id, bit, cls, requiresTypes, apply(Node)->Node?}` per row; ~600 LOC total for all 12.
**First 12 (all R except where marked), in this build order** (value from section 6, safety from section 5):
1. `Coalesce` (#1 ternary/if forms)  2. `NullAware` (#2)  3. `IsNullOrEmpty` + `Empty/NonEmpty` (#3,#4)  4. `bool-return` (#5)
5. `==true/false`, `!!`, `if(true)` fold (#6)  6. temp-then-return (#7)  7. `Cond` lowering of if/else-return (#20)
8. NNF / De Morgan on bool (#8)  9. `Any`/`All` loop+HOF (#11,#12; first loop-IR rules, small and R)  10. `Collect` (#9, D tagged unless materialised-once)  11. nested-if merge (#25)  12. commutative sort for int/bool pairs (#17, typed). Defer: `Concat` (#15) and `Fold` (#10) until the measured string/fold frequency justifies; defer PDG reorder (#18) and behavioural hashing to later tiers.
**Plugging into the Merkle level hash.** Assumption: unit hash = Merkle tree where `H(node) = SHA(kind, tokenOrLiteralPolicy, H(child_1..n))` with levels L0 exact, L1 alpha-renamed, L2 literal-abstracted, L3 type/name-abstracted (the existing A0..A3 of dupes/03). L4 adds:
1. Build the node tree from the AST (resolved when available). 2. Bottom-up `canon(n)`: canonicalise children first, then try rules at `n`; a rewrite yields a new node whose children are already canonical, so its hash needs only a lookup in the hash-cons table (memoised: `Map<hash, Node>`; cost O(new nodes), not O(tree) per rule). 3. `H4(n) = H(kind, H4(children))` over the *rewritten* tree, computed after the same renaming (L1) and optional literal/type abstraction (L2/L3), i.e. L4 composes with them: key = (L4, A-level).
4. Every node carries `firedBits` (OR of children and own rule bits); store it beside `H4` and expose `replaceable = firedBits & D_MASK == 0` to the clone/fix layers. 5. Keep original source ranges on nodes for reporting; never rewrite source (08 sec.1). 6. Cap: <=4 passes and a node-growth guard; log cap hits (must be 0 on the corpus). 7. Because hashes are memoised by child hash, a changed function only re-canonicalises its changed subtrees (incremental scans, cache key = file hash + rule-set version).
**Tests** (extends 08 sec.7): idempotence `canon(canon(x)) == canon(x)`; confluence via randomised rule order + critical-pair overlap tests per rule pair; golden pairs and negative twins per row of section 7; measure rule fire-rate per corpus and alert on 10x change.
**Open before building:** (a) label a pair corpus to measure *pair-level* recall gain (research/13); (b) decide resolved vs unresolved parsing for L4 (typed rules need resolution; cost per research/09); (c) purity oracle shared by rows 9, 10, 12, 18.

## 9. Sources (primary / near-primary; see fetch caveat at top)
1. egg: Fast and Extensible Equality Saturation (POPL'21) https://arxiv.org/abs/2004.03082  (abstract via search)
2. Tate, Stepp, Tatlock, Lerner, Equality Saturation (POPL'09) https://www.cs.cornell.edu/~ross/publications/eqsat/
3. LLVM InstCombine contributor guide (constants canonicalised right) https://rocm.docs.amd.com/projects/llvm-project/en/docs-7.2.3/LLVM/llvm/html/InstCombineContributorGuide.html
4. LLVM commit "Remove some of the complexity-based canonicalization" (#91185) https://llvm.googlesource.com/llvm-project/+/a105877646d68e48cdeeeadd9d1e075dc3c5d68d
5. Souper: A Synthesizing Superoptimizer https://arxiv.org/abs/1711.04422 and https://github.com/google/souper
6. Cranelift aegraphs, Fallin, EGRAPHS'23 https://cfallin.org/pubs/egraphs2023_aegraphs_slides.pdf ; crate docs https://docs.rs/cranelift-egraph
7. ISLE (Cranelift rewrite DSL) https://cfallin.org/blog/2023/01/20/cranelift-isle/ ; https://docs.rs/cranelift-isle
8. Herbie, Panchekha et al. PLDI'15 https://homes.cs.washington.edu/~ztatlock/599z-17sp/papers/herbie-panchekha-pldi15.pdf
9. GPLAG, Liu et al. KDD'06 https://www.doi.org/10.1145/1150402.1150522
10. Code Relatives / DyCLINK, Su et al. FSE'16 https://par.nsf.gov/biblio/10112154
11. EQMiner, Jiang & Su ISSTA'09 https://bibtex.github.io/ISSTA-2009-JiangS.html ; Deissenboeck et al. re-evaluation https://arxiv.org/pdf/1801.06107
12. Weisfeiler-Lehman Graph Kernels, JMLR 12 (2011) https://www.jmlr.org/papers/v12/shervashidze11a.html
13. Knuth-Bendix completion https://en.wikipedia.org/wiki/Knuth%E2%80%93Bendix_completion_algorithm ; Baader & Nipkow, Term Rewriting and All That https://www.proof.cit.tum.de/~nipkow/TRaAT
14. Dart SDK `Iterable` (lazy map/where) https://dart.googlesource.com/sdk/+/refs/heads/beta/sdk/lib/core/iterable.dart
