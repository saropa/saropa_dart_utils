# 01 Merkle / alpha-invariant hashing of code at every granularity

Status: research + design. No code changed. [K] = from memory, not verified this session.
Network note: WebFetch could not resolve arxiv.org / unison-lang.org (not in the session allowlist), so
primary papers were NOT read in full; facts below come from WebSearch result text plus [K] memory.
Re-verify the [K] items once those hosts are allowed.

## 1. Sources (URL -> what it gave)
1. Maziarz et al., Hashing Modulo Alpha-Equivalence, PLDI 2021: https://www.microsoft.com/en-us/research/publication/hashing-modulo-alpha-equivalence-2/ ; PDF https://arxiv.org/pdf/2105.02856 (hash of every subexpression, O(n log^2 n), one weak commutative combiner, proven strong).
2. Reference impl (Haskell + benchmarks): https://github.com/microsoft/hash-modulo-alpha
3. Unison "big idea": https://www.unison-lang.org/docs/the-big-idea/ (hash = SHA3-512 of structure, names excluded, de Bruijn indices; `id x = x` == `identity a = a`).
4. Unison hashes reference: https://www.unison-lang.org/docs/language-reference/hashes (cycle members are `#x.n`: x = hash of the cycle, n = index in it).
5. Unison literal hash references: https://unison-lang.org/docs/language-reference/literal-hash-references
6. Baxter et al., Clone Detection Using Abstract Syntax Trees, ICSM 1998: https://bibtex.github.io/ICSM-1998-BaxterYMSB.html (exact + near-miss clones on arbitrary fragments, C, 400K SLOC); survey of pragmatics https://arxiv.org/pdf/1703.10860
7. Jiang et al., DECKARD (ICSE 2007): https://www.cs.ucdavis.edu/~su/publications/icse07.pdf (subtree -> characteristic vector, LSH, sliding-window "stride" for sibling sequences, similarity param).
8. Conchon & Filliatre, Type-safe modular hash-consing: https://usr.lmf.cnrs.fr/~jcf/ftp/publis/hash-consing2.pdf (unique tag + stored hash per node, weak table); Rust analogue https://docs.rs/crate/hashconsing/0.5.0
9. Benet, IPFS whitepaper (Merkle DAG generalising git): https://arxiv.org/pdf/1407.3561 ; Merkle DAG overview https://rya-sge.github.io/access-denied/2025/04/09/merkle-dag
10. Directed Graph Hashing (SCC condensation then hash components; Merkle needs a DAG): https://arxiv.org/pdf/2002.06653
11. Fugue, cryptographic hashes and dependency cycles: https://blog.fugue.co/2016-05-18-cryptographic-hashes-and-dependency-cycles.html
12. Survey of clone detection: https://arxiv.org/pdf/2306.16171
Nix store: no source found by search; from memory [K] store path = hash of derivation inputs (input-addressed) or of output content (CA derivations).

## 2. Findings per topic
### 2.1 Unison
- Hashed: the definition's normalised term/type tree (constructors, literals, builtin refs, and REFERENCES TO OTHER DEFINITIONS BY THEIR HASH). Bound variables become de Bruijn indices. [3,4]
- NOT hashed: the definition's own name, local variable names, docs/comments, any metadata (names live in a separate name->hash table). [3]
- Merkle property: a reference is the callee's hash, so a change anywhere below changes every ancestor's hash (and only ancestors). [3]
- Cycles: mutually recursive group is hashed as ONE unit; each member is addressed as (groupHash, index) [4]. Member order inside the group must be canonical [K: Unison sorts by a first-pass hash with references to group members replaced by their index]. Same idea as SCC condensation [10,11].
- Lesson for us: separate "what is the identity" (structure + callee hashes) from "what is a label" (names). Our names matter only at L0.

### 2.2 Hashing modulo alpha (Maziarz) [1,2] ([K] details)
- Goal: one pass, hash of EVERY subexpression, equal iff alpha-equivalent. Naive: de Bruijn-convert each subtree separately = O(n) per subtree = O(n^2) on deep/unbalanced trees; the "locally nameless" shortcut still needs O(n) substitution per binder.
- Key idea: e-summary of a subtree = (structure, freeVarMap). `structure` = tree shape with binders replaced by a "position tree" saying WHERE the bound var occurs (PTHere / PTLeft / PTRight / PTBoth); `freeVarMap` = name -> position tree of its occurrences in this subtree. Hash(e) = H(structureHash, mapHash).
- Lam x body: look x up in body's map, remove it, put its position tree (or "unused") into structure. Variable name disappears; only position remains.
- App f a: merge the two maps. Merge SMALLER INTO LARGER (O(small log) work, like small-to-large union), record in structure which side was bigger. Pairs from the bigger map are untouched. This gives O(n log n) map ops and a further log from map/hash cost: O(n log^2 n).
- mapHash is a COMMUTATIVE (XOR/add of per-entry hashes) so an entry insert/delete updates it in O(1) without rescanning. Paper proves this weak combiner at that single point is still strong (collision prob ~ O(n/2^b)) [1].
- FREE VARIABLES: kept by NAME in the map (names of free vars are significant: `x+1` != `y+1` unless x,y bound). This is what makes sub-blocks work: a subtree's free vars are its PARAMETERS. Two subtrees with equal hash have free vars in corresponding positions -> parameter binding is a position-wise zip of the two maps ordered by first occurrence.

### 2.3 Hash-consing / Merkle DAG / incremental
- Hash-consing [8]: intern (kind, childIds, payload) -> unique id; equal hash == same id == O(1) equality; structural sharing gives DAG, memory ~ distinct subtrees. Merkle DAG [9]: node id = H(kind, payload, child ids); identical subtrees stored once (git trees, IPFS, Nix).
- Incremental edit: rehash only the edited node and its ancestors (O(depth)); siblings reuse stored hashes. With file-level content hash as the cache key, an unchanged file costs 0.
- Caveat: Merkle ids that include free-var NAMES are not shareable across scopes; so store two hashes per node (closed-form alpha hash + names-bearing L0 hash).

### 2.4 CloneDR [6,7] ([K] details)
- Hash every subtree into buckets (hash ignoring/perturbing leaf identifiers so near-misses collide), then compare pairs only within a bucket with similarity S = 2*Shared/(2*Shared+L+R) over node counts; threshold ~0.9-ish and minimum mass (min nodes) to avoid trivial clones.
- Sequence clones: for list-like parents (statement lists, args) hash windows of k consecutive siblings (k>=min), extend maximally. Generalising: after finding pair, anti-unify to yield a template with holes (= parameters).
- DECKARD [7] instead uses vectors + LSH with a stride window; approximates, loses exactness. We use exact hashes for L0-L2 and approximate (MinHash/vectors) only as optional L5 fallback.

### 2.5 Sequences, commutativity, unordered children
- Statement lists: ordered. Node hash = H(kind, c1..cn). Window hash for sub-sequences of a block: rolling polynomial hash over child hashes (h_i..h_j) = prefix[j]-prefix[i-1]*B^(j-i+1) mod 2^61-1 (use two moduli or 128-bit mixing for final key). Index every window of length >= minStmts (default 3) and <= 12 to bound blowup: O(n*maxLen) entries.
- Window free vars = union of children maps minus vars bound inside (declared in earlier window stmts) -> parameters; vars ASSIGNED in the window and used after = outputs (note for extract-method, flag only).
- Commutative ops (+ * && || == != & | ^) only when operand types are not user-overloaded-sensitive: sort operand hashes before combining at L2+; at L0/L1 keep order. Default: do NOT canonicalise unless both operands are pure (no calls) -- avoids merging a()+b() with b()+a().
- Unordered: named arguments (sort by name; name is semantic so stays in payload), map/set literal entries ONLY for const sets (order of iteration observable otherwise), class members (sort by member signature hash), import lists, `case` patterns order is NOT commutative (first match wins).

## 3. The abstraction ladder (hash stored on every node)
| L | Name | Stripped / collapsed | Payload kept | Use |
|---|------|----------------------|--------------|-----|
| L0 | exact tokens | comments, whitespace, formatting, trailing commas, redundant parens | all identifiers, literals, operators | true copy/paste; stale vendored copies |
| L1 | alpha | local var/param/loop names -> de Bruijn / position trees (Maziarz) | literals, types, callee names, field names, free vars BY NAME | "same logic, renamed locals"; library-function match WITH param binding |
| L2 | literal-abstract | + literal values -> kind token (int/str/bool/null/double); keep literal if in a 'magic' set {0,1,-1,'',true,false,null} optional | types, callee names | same code with different constants (also finds magic-number dupes); params gain constant holes |
| L3 | shape | + identifiers, type names, callee/member names -> `ID`; keep operators, control-flow kinds, arity | node kinds, operators, child counts | structurally similar code (copy-edit); candidates only, needs L1/L2 confirm |
| L4 | idiom | + canonical rewrites: `if(c){return a}else{return b}`==`return c?a:b`; `!(a==b)`==`a!=b`; `for` over list == `for-in`; `x=x+1`==`x+=1`; null-aware `a==null?b:a`==`a??b`; `.length==0`==`.isEmpty`; collection-if == `if` stmt adding | normalised tree | idiom-level dupes and library match across styles |
Rules: each level's hash is H(level-tag, kind, levelPayload, childHashes_at_same_level). Higher L = coarser = more collisions; lookups go L0 -> L4 (precision to recall). Report the HIGHEST (most exact) level at which two nodes match.

## 4. Dart-specific design (package:analyzer AST, resolved or unresolved)
Hashed node kinds (statements and expressions; skip Directive, Comment, Annotation unless semantic): Block, ExpressionStatement, VariableDeclarationStatement, If, For (3 forms), While, DoWhile, Switch stmt/expr + cases/patterns, Try/Catch/Finally, Return, Throw, Rethrow, Break/Continue (label at L0), Yield, Assert, MethodInvocation, FunctionExpressionInvocation, Binary, Prefix, Postfix, Assignment, Conditional, PropertyAccess/PrefixedIdentifier, IndexExpression, Cascade, Await, As/Is, ListLiteral/SetOrMap, Record, StringInterpolation, FunctionExpression (closure), MethodDeclaration/FunctionDeclaration (the unit of library match), Class body members.
Payload per node (L1 baseline; L0 adds names; L2/L3 coarsen):
- Operators: token type. Is/As: negation flag. Null-aware flags (`?.`, `?[`, `..?`, `!`): always kept (semantic).
- Literals: kind + value (L0/L1); kind only (L2+). StringInterpolation: ordered list of (string-chunk | expr) -- chunk text is a literal.
- Identifiers: LOCAL (declared in a hashed scope) -> position/de Bruijn at L1+; FREE -> name at L1, `ID` at L3. Resolved element for top-level/member refs: use library+declaration ID (enclosing-lib URI + name) at L1 when resolved, fall back to name when unresolved; `this`/implicit-this members hash as member name.
- Types: L0/L1 full type text (with type args; `List<int>` != `List<String>`), L2 same, L3 `T`. Type parameters of the enclosing generic function are BOUND -> alpha-renamed like locals (`<T>` vs `<E>`).
- Declarations of locals: modifier set (late/final/const/var) kept at L0-L2 (final vs non-final affects semantics of reassign; `late` alters init); L3 drops. Declared type optional: `var x = 1` vs `int x = 1` unify at L4 only.
- Cascades: node = (targetHash, ordered sections [each: op `..`/`?..`, selector chain]). Target is evaluated once: do NOT desugar to repeated target access.
- Collection-if/for/spread (`...`, `...?`): distinct node kinds with condition/iterable + body; for-element binds its loop var (alpha). Order of elements in a list literal is ordered.
- Named args: sorted by name, name kept in payload at L0-L2; positional stay in order; `required` is declaration-side only. At L3, named arg = (`NAMED`, valueHash) sorted by value-hash.
- Extension calls: resolved -> hash by (extension decl id, member); unresolved `x.foo()` is indistinguishable from method call at L3 (fine, shape-only).
- async/await: function-level flags {async, async*, sync*} are part of the FunctionBody payload (changes return semantics); `await`, `yield`, `yield*` are nodes. Futures `.then` chain != await at L1 (merge only at L4 if ever).
- Closures: FunctionExpression binds its params (alpha). Free vars of the closure are captured -> appear as free vars of the enclosing subtree. Tear-offs (`foo`, `A.new`) are identifiers/ConstructorReference.
- Patterns (Dart 3): pattern variable declarations bind -> alpha; record/object/list patterns by structure.
- Const-ness: `const` keyword on literals/constructors kept (canonicalisation semantics).
- Ignore: comments, doc comments, `// ignore:`, redundant parens, trailing commas, `new`, optional `const` inferred in const context (when resolved).

## 5. Algorithm (one pass, all levels, all subtrees)
```
struct Node { kind, payload0..4, kids[], }        // payloadL = level-specific bytes
struct Summ { u128 h[5];           // per-level structural hashes (see below)
              Map<Name,PosHash> fv; u128 fvHash; int size; }   // fv = free vars of subtree
visit(n, scope):
  kids = [visit(c, scope') for c in n.children]
  if n binds vars B (decl, closure params, for-var, catch, pattern, generic T):
      for each v in B: pt = kids.bodyOf(v).fv.remove(v)   // position tree hash or UNUSED
      bindInfo[v] = pt                                    // goes into STRUCTURE (replaces the name)
  structure[L] = mix(L, n.kind, n.payload[L], [kids[i].h[L]], bindInfo, orderTag)
  fv = mergeSmallIntoLarge(kids.fv)  // entries: name -> posTree (Here/L/R/Both combined with child index path hash)
  fvHash = XOR-fold of mix(name,posTree) over fv        // commutative, O(1) update
  h[L] = mix(structure[L], fvHash_L)  where fvHash_L uses name at L0..L2, `FREE` at L3+ (L3 keeps positions only)
  record(n): index.add((L, h[L]) -> Occ{file,span,kind,size, paramsOrder})
```
- paramsOrder = free vars sorted by (first occurrence in preorder); stored as list of (name, type?) at the occurrence.
- Complexity: O(n log^2 n) at L1 per Maziarz; L0/L2/L3/L4 need no variable maps (L0 uses names directly so plain Merkle O(n); L3 is plain Merkle) -> cost is dominated by L1/L2.
- Cycles: top-level recursive functions/classes referencing each other: Tarjan SCC over resolved call graph; hash SCC as unit with member index (Unison style) ONLY for L-library-matching of whole declarations; for intra-body subtree hashes treat call-to-other-decl as `callee name` (no recursion), so no SCC needed for subtree index.
- Windows: for each block's kids, prefix-hash array per level; emit windows len 3..12.
- L4 = run normaliser rewrites on a copy of the node then same hasher (rewrites are local, table-driven).

## 6. Free variables = parameters (library matching)
- If project subtree P and library function body F have equal L1 hash, then F's formal parameters (+ free names it reads, e.g. private fields -> not matchable) align by position with P's fv list: binding[i] = P.fv[i] (an expression or a variable of the enclosing scope). Output: "replace with `lib.f(P.fv[0], P.fv[1])`".
- Pre-step: library index stores for each function body its param list and the alpha hash of the BODY with params treated as free (so Lam-binding is stripped, matching a bare block).
- Equal hash and equal fv COUNT; position-tree equality ensures each param is used in the same places, so binding is injective; a param bound to the same expression twice is allowed (`f(a,a)`).
- Argument expressions are not just variables: if P is `x.trim().isEmpty` embedded in larger expr, match at the sub-expression node whose fv is {x} -> param = x. Result expression of F must equal P's value (return statement vs. expression): hash F.returnExpr, not the Block, for expression-bodied matches. Block matches need "all paths return" check.
- Types of binding: when resolved, check P.fv[i].type is assignable to the param type; otherwise report as "possible".

## 7. Index structure and memory (1M LOC)
- Key (level u8, hash u128) -> posting list of Occ {fileId u32, startOff u32, len u32 (or endOff), kind u8, size u16, nodeId}. Params list stored lazily (recompute from file when reported; store only fvCount u8 + fvOrderHash u64 in the occ for quick filter).
- Size: ~1M LOC -> ~10M AST nodes; keep only statement/expression nodes of size >= 3 nodes and block windows: est 4M indexed nodes x 5 levels. Dedup of identical keys is the point. Occ 24 B x 4M x 5 = 480 MB worst case if stored naively; mitigations: store L0..L4 hash as 5 x 16 B in a per-node struct (80 B x 4M = 320 MB) is worse; better: per-level sorted array of (hash64 prefix, nodeId) = 12 B x 4M x 5 = 240 MB, with full 128-bit kept in per-node table only for L1,L3 (32 B x 4M = 128 MB). Persist to a columnar file; mmap. Realistic target: 300-500 MB RAM peak, ~150 MB on disk, 20-40 s hash pass (Dart analyzer parse dominates).
- Min-size threshold (default 6 nodes / 2 statements) cuts postings ~10x; drop L0 postings for nodes where L1 is unique (singleton), keep only buckets with >=2 entries after a first pass -> index shrinks to duplicate candidates only.
- Library side: index saropa_dart_utils function bodies (~thousands of nodes) at all levels incl. whole-body and each sub-block; probe project nodes against it first (small side builds hash set, project streams through).
- Incremental: store per file {contentHash, per-node hashes}; on edit re-parse that file only; global buckets updated by removing the file's old postings.

## 8. Risks and mitigations
- Collisions: use 128-bit (xxh3-128 or 2x64 with different seeds, or truncated SHA-256 for persisted keys). Birthday at 10^7 nodes x 5 levels: ~2^-76 for 128-bit. 64-bit would give ~2^-17 per pair set = visible false merges; unacceptable. Always verify candidate pairs by structural compare (cheap on hit) before reporting.
- Commutative XOR map hash is weak by design; per Maziarz it is only combined with strong structure hash; use a multiplicative per-entry mix (not plain XOR of raw hashes) to avoid cancellation (a^a=0): use addition mod 2^128 of mix(name,pos).
- False merges from payload omission: type args, nullability markers, `late/final/const`, async flavour, `?.` vs `.`, named-arg names, operator tokens, resolved callee identity, string-interpolation chunks, `new`-less const. Include a node-kind tag AND child count AND level tag in every combine (domain separation) so `f(a,b)` != `[a,b]`.
- False splits: formatting, parens, `this.`, optional `const`/`new`, unresolved vs resolved callee (decide ONE policy per run: resolved-only when analysis available, else names); generated code (`*.g.dart`) excluded by default.
- Alpha pitfalls: shadowing (handled by nearest-binder rule), variables captured by closures, same name as a field (resolve via scope, else tag `FIELD:name`), `late` init order, labels, cascade-in-scope.
- Semantic equivalence is NOT proven: equal hash = same text modulo renaming; side effects through free fields/globals are part of fv names so they stay distinguished at L1.
- Overlap noise: nested subtrees of one duplicate all hit; report maximal (largest) match only, suppress children whose parent already matched at the same occurrence set.
- L3/L4 noise: report only with size >= threshold and require L1 or L2 confirmation of >= X% of children for "near clone" labels.
- Cost risk: L1 map merges on pathological long blocks (10k-statement const lists): cap fv map size, skip nodes with > 64 free vars.
