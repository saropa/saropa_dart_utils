# 05 - Unified Logic Fingerprint (ULF) prototype

Status: working prototype, no git commit. Code: `tool/scanner/lib/src/ulf/*`, `lib/src/commands/{ulf_command,group_ulf}.dart`
(+1 line in `runner_wiring.dart`), tests `test/ulf/ulf_test.dart` (14 tests, green). Run: `saropa_scan ulf
index|stats|lookup|dupes|libmatch|fuzzy|collide|hit|scaling` (library corpus auto-found, or `--lib` / `SAROPA_UTILS_LIB`).
Every command re-indexes (no on-disk index yet): 41k-line lib ~1 s (JIT), 400k lines ~1.4 s of index work (AOT).

## Design as built
- One recursive pass per file over `parseString` ASTs, bottom-up. Per recorded node n and level L0..L3 a 128-bit hash
  `H_L(n)` = two independent 64-bit lanes (murmur-ish multiply/xorshift; lane B rotates + other constants), no allocation in the
  token/child mix path (typed-list frames per depth, one Int32 arena for free-variable lists).
- Levels: L0 exact tokens; L1 locals alpha-renamed, free variables are positional holes, `var/final` + local type annotations
  dropped, declaration names dropped; L2 = L1 + literal values abstracted (null kept); L3 = L2 + member/callee/type names abstracted
  (shape only). Normalised: comments/format/trailing commas/parens/annotations gone, `null == x` = `x == null`, `a.b` identical
  whether PrefixedIdentifier or PropertyAccess.
- Alpha scheme (Maziarz-style, first-occurrence-in-subtree): every node exports its ordered list of free variables. A child hash is
  computed against the child's own numbering 0..k-1; the parent mixes `child hash + (child hole -> parent hole index)` for every
  child. Binder occurrences carry a D flag and are removed at scope-closing nodes (Block, for, catch, lambda, method, switch member,
  if-pattern...). Hence H(subtree) never sees enclosing scope; `g(a,a)` != `g(a,b)` (identification pattern is hashed).
- Variables: identifier is a hole if it resolves in the scope stack, or (heuristic, no resolution) starts lowercase/`_`, is not a
  callee/member name, not an import prefix. `this` is hole `this`. In library extension members, unqualified `length`/`trim()` hash
  as `this.length` (heuristic list of core members) so `s.length > 3` equals the extension body `length > 3`.
- Statement lists (Block, switch member): the retained child results give a rolling hash of every window of 2..10 statements (always
  also the whole block), each with its own hole list (vars declared inside the window are bound). Window hash == "sequence" hash;
  Block hash = mix(Block, whole-sequence hash). Window records point to their right/left extension (parent / parent2) so
  `dupes` can suppress sub-windows.
- Per node stored (columnar, ~115 B + 64 B hashes): file, range, nearest recorded ancestor, depth, token count, kind, free-variable
  list (names + first-occurrence offsets, nodes >= 4 tokens). Recorded = statements, expressions (>= 2 tokens), blocks, bodies,
  members, catch/switch cases. Index = open-addressing table per level, buckets as chains in an Int32 `next` array (no per-bucket list).
- Library members (public extension / static / top-level) register body, `return expr` and window refs: `libmatch` = project node
  in the same bucket as a member ref; hole k of the project node binds to hole k of the member body (names known), giving the call:
  `a.isSameDateOnly(b)`. Filters: stateless body only (all holes are params or `this`), no `_private`/`toString`/`==`/`build`, no
  string/collection-literal shapes, outermost match only.
- Fuzzy: per recorded node (>= 30 tokens) MinHash k=64 over the set of descendants' L2 hashes (bottom-up min, 64 mult-adds per node),
  16 bands x 4 rows LSH, est. Jaccard >= 0.7, same node kind, not nested/overlapping, maximal = parent pair not also similar.

## Numbers
(a) Scale (saropa_lints x3 = 1.14 M lines, 2567 files, + 54k-node lib corpus): parse 1.7-1.9 s, hash 1.6-2.1 s, index 0.7 s, 5.2 s wall,
RSS 355 MB (table 232 MB + level indexes 173 MB), 1.43 M nodes (393k are windows) => ~280 B/node. Single saropa_lints (406k lines): 2.4 s end to end
including `dupes`, 179 MB RSS. Hashing cost is below parse cost; 3.7-6.7 union-merge steps per node in real code.
Dedup (distinct/nodes, saropa_lints 514k nodes): L0 .687, L1 .564, L2 .472, L3 .378.
(b) Hit rate, 150 sampled library members (public, extension/static, stateless, 8..150 tokens; 850 eligible), each re-implemented 4 ways
(recv/params renamed; generator reuses the same implicit-this heuristic, so the extension share is optimistic):
| variant | L0 | L1 | L2 | L3 | missed |
| A reformat+comments | 72 | 77 | 1 | 0 | 0 |
| B all locals/params renamed | 0 | 150 | 0 | 0 | 0 |
| C B + every literal changed | 0 | 52 | 98 | 0 | 0 |
| D C + every method/property name changed | 0 | 7 | 12 | 130 | 1 |
Ambiguity at the level of the hit (other LIBRARY nodes sharing the hash): median 0, mean 0.0 (L1) / 0.3 (L3), max 8 (L3).
Before the fixes the first runs missed 15-35%: contextual-keyword variable names (`out`), import prefixes (`math.pow`), implicit-this
on call targets, generators - all were real hasher/bench bugs found by this experiment.
(c) Real projects, nodes >= 8 tokens equal to a callable library member body (outermost only):
| corpus | L1 | L2 | L3 |
| saropa_lints | 19 nodes / 5 members | 20 / 6 | 51 / 17 |
| saropa_drift_advisor | 0 | 1 / 1 | 9 / 8 |
| demo | 6 / 6 | 6 / 6 | 9 / 8 |
L1 lints: all 19 are true duplicates: 10x `if (x != null) l.add(x)` = `addNotNull`, 4x `m.values.fold<int>(0,(s,l)=>s+l.length)` =
`MapExtensions.countItems`, 3x `t == 0 ? 0 : a / t` = `percentageOf`, `fold(0.0,(a,b)=>a+b)` = `rollupSum`,
`xs.map((e)=>e.toLowerCase()).toList()`. L2 adds `wrapCsvQuotes`. L3 hits are noise (`a.x == b.x && a.y == b.y` "equals" `isSameDay`):
L3 is a shortlist/fuzzy bucket, never a verdict. Without the stateless/public filters L1 had 63 nodes in lints (toString,
`LruCache.clear()` over private fields) = 70% noise. Two lib members with identical bodies (`startOfDay`/`toDateOnly`) are reported as
2 candidates for the same node (demo) - the index exposes lib-internal duplicates for free.
(d) In-project maximal repeated subtrees, min 20 tokens (groups): drift L0 44 / L1 70 / L2 102 / L3 141; lints 835 / 1408 / 2111 / 2744.
Top L1 in lints are statement-sequence boilerplate: x65 `final ExtendsClause? e = node.extendsClause; if (e == null) return;`
(architecture_rules.dart:81), x56 constructor-type guard (disposal_rules:2456), x41 `target == null` guard (expect_length fix), x21
member loop Block (disposal_rules:144). L2 additionally x45 `hasOnError` argument loop (async_rules:3309), x40 `head.contains('GENERATED CODE') || ...`
chain, x24 `hasErrorBuilder` loop (image_rules:441).
vs existing `dupes` (default thresholds): drift 26 clusters/137 findings; ULF L2 (>= 12 tok, >= 3 occ) covers 98% of the old lines and 25/26
clusters but yields 79 groups, 41 not seen by old (e.g. 15x `res.statusCode=500; contentType=json; setCors(res)` - real helper candidates;
old only sees expressions). lints: old 258 clusters/1350 findings (3.3 s); ULF L2 covers 90% of old lines (L1 59%), 38 old clusters
missed (expressions < 12 tokens, Type-3 near duplicates); ULF finds 1522 other groups at L2, ~half of the top ones are L2 literal-abstraction
artifacts (981x `static const LintCode _code = LintCode(...)`), so L2 needs a size/entropy floor on data-like code. ULF L1 on lints: 2.4 s.
(e) Collision test (`ulf collide`, test): canonical L1 text of every node vs 128-bit hash: lib 54,267 nodes -> 35,356 distinct texts =
35,356 distinct hashes, drift+lib 84,341 -> 55,615 = 55,615: 0 collisions, 0 non-determinism. Guard works: truncated to 24 bits it
reports 93 collisions. (It checks hash injectivity vs the scheme; scheme semantics are covered by the alpha tests.)
Fuzzy (>= 30-token nodes, J >= 0.7): lib/ 4,341 nodes: exact-only (L2-equal) 91 pairs / 36 maximal; extra near-miss 20 pairs / 16 maximal (+44%);
drift 259/122 vs +53/42; lints 2,994/1,065 vs +3,369/2,403 (2.6 s incl. indexing). Examples: lru_cache vs size_limit_cache (J .70),
glob_utils two near-identical match blocks (J .72-.78), dijkstra twin loops (.75).
Complexity probe (`ulf scaling`): cost = sum over nodes of #free vars (linear union search, ~1 ns/step). deep nesting: linear
(parser itself stops at ~500 nested levels). One call with k distinct free vars: k=1000 9 ms, k=4000 138 ms (quadratic in k).
Pathological "every nesting level uses all earlier vars" (528 KB function): 2.4 s, 1.2 G steps. Real code stays at ~4-7 steps/node.

## Surprises
1. Contextual keywords (`out`, `on`, `of`) are KEYWORD tokens, not IDENTIFIER: binders must be taken from AST getters, not token type.
2. Import prefixes and private top-level constants look like variables; as holes they poison matching, so prefixes are names and
   bodies with non-param holes are classed "stateful" and excluded from libmatch.
3. Lowering all of `this`/implicit-this/params into holes makes an extension body and a free function hash-identical for free.
4. Windows are 27% of all records but carry most real duplicates (guard clauses, handler boilerplate); the single-expression view misses them.
5. Child statements are not explained by a repeated window that contains them (x45 loop reported with its x45 window).

## What the unified lookup gives
One bucket answers both questions with the same key; project/lib are just flags. Compared with today: catalog patterns are
hand-written/generated per member, the clone detector is expression/blocks-by-statement-count; ULF indexes EVERY sub-block of EVERY member
automatically (a util appearing as the middle 3 statements of a 40-line method is found), reports the arguments from hole bindings,
orders hits by abstraction level (L1 trust, L2 review, L3 shortlist), and `lookup file:line` shows all levels and all twins in one tree.
New members need no catalog entry. Lib-internal duplicates and ambiguous members surface as bucket size > 1.

## Honest limits
No type resolution: `x.length` vs list vs string, import prefixes, shadowing by fields, extension implicit-this list are heuristics;
hole binding gives names, not types or side-effect safety (needs the existing verify step). Commutativity/operand order, `if/else` vs
ternary, loop-form changes, reordered independent statements are not normalised (fuzzy/MinHash only partly covers). Type-3 near-miss
needs the LSH layer (MinHash over a set, so repeated children collapse). Windows capped at 10 statements. Hash equality at L1 does
not prove semantic equality (same shape, different library `isEmpty`). Memory ~280 B/node; the index is in-memory only. Union search is
O(k) per entry (Maziarz' O(n log^2 n) smaller-into-larger + xor-hashed maps is the fix if pathological code matters).

## Next steps
1. Persist per-file node tables (hash columns + ranges) keyed by content hash so incremental scans re-hash only changed files.
2. Window-aware suppression (statement explained by a containing repeated window) and library-side `ref` kinds for partial windows.
3. Feed `libmatch` L1/L2 hits into the existing `fix` rewrite (bindings -> call args + import), keeping `verify-equivalence`.
4. Resolved-AST mode (types) to turn the lowercase-hole and implicit-this heuristics into facts; add commutative normalisation for ==, &&, ||, +.
5. Replace the catalog generator by "library members = indexed roots" (already how libmatch works); keep curated aliases only for semantics.
6. Use fuzzy L3-bucket + MinHash shortlist, then anti-unification (existing `anti_unifier`) to produce the extract-function proposal.
