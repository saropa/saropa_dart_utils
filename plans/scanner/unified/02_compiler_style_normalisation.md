# 02 - Compiler-style normalisation for identity and similarity

Scope: what compilers, linkers and binary-diff tools do to make code comparable, and what to copy for Dart
SOURCE analysis. Tags: [K] = from memory, not verified this session. Experiment dated 2026-12-01, Dart 3.9.4.
Blocked hosts (not allowed in the session network): llvm.org, www.zynamics.com, riverloopsecurity.com.

## 1. Identical code folding (ICF / function merging)
- LLVM MergeFunctions: hash the function *structure* first, then compare with `FunctionComparator`, which needs a
  TOTAL ORDER (a<=b or b<=a), so functions live in an ordered tree. "Collisions in the hash affect the speed of the
  pass but not the correctness" (header comment, [S4]). Types are compared structurally and bitcast-equivalent
  pointer types are treated as equal [K]. Matches are folded to a thunk/alias. Rust enabled it by default [S5].
- lld ICF [S3]: hash of contents + relocations (xxh3), hashes propagated over relocation edges for 7 rounds, then
  equality is a fixed point: constant parts compared once, relocation targets must sit in the same class; classes
  split until stable. Eligibility is decided first (non-writable, live, no unwind-table mismatch).
  Lesson: identity of a unit = its own content + the classes of what it references. Hash only pre-filters.
- `--icf=safe` vs `all` [S1][S2]: folding breaks pointer identity (two functions now share an address). `safe` uses an
  address-significance table (SHT_LLVM_ADDRSIG) to fold only functions whose address is never compared; size win
  -0.8% (safe) vs -2% (all) on clang (author's measurement). gold's Safe ICF [S6] does the same by pointer analysis.
- R8/ProGuard, Go [K]: R8 dedupes methods with identical bytecode and merges classes; Go's linker folds nothing
  by default. Not verified here.
- False-merge pitfalls: address identity, exception/unwind tables, differing section flags, and semantic context
  invisible to the unit (same bytes, different target of an inlined call). For us: same tokens, different resolved
  callee/receiver type is the equivalent trap.

## 2. SSA, value numbering, canonical forms
- Value numbering assigns equal numbers to provably equal computations; Alpern-Wegman-Zadeck (POPL'88) [S7] is a
  conservative partition-refinement over a value graph: "equal" is always truly equal, but not every equality is found
  (equivalence is undecidable). Rosen/Ruthing extensions add normalisation to gain precision [S7].
- Canonical forms used before hashing [K]: commutative operand sort, constant folding, `x*2`/`x<<1`, loop
  canonicalisation (`for`/`while` to header/latch/exit), CFG simplify (merge straight-line blocks, drop empty ones),
  variables replaced by value numbers (the compiler version of "a, b, c by first use").
- Copy for source: operand sort for `==, !=, &&, ||, +, *`; `a != null` vs `null != a`; De Bruijn-style variable
  renaming (first-use index) = value numbering restricted to a single expression tree.

## 3. Binary diffing: many hashes, matched strict to loose
- BinDiff [S8][S9]: runs an ordered list of function matchers (exact hash, then prime-signature (small prime
  product, SPP), then MD-index on flow graph and call graph, then call-graph propagation: once A~A' matched, try
  callers/callees; then basic-block matching inside matched pairs). Each carries a confidence; weak matchers only run on
  what the strict ones left unmatched.
- Small prime product [S9]: each mnemonic -> prime, multiply. Order-insensitive, "low false positives, high false
  negatives, content only". MD-index [S9]: structure only (CFG topology), "many false positives". They are opposite
  failure modes, so combine them.
- Diaphora [S10][S11]: ordered heuristics: bytes hash (ratio 1.0), function hash, AST/pseudo-code hash (hash of the
  decompiler AST), then partial ones (same nodes/edges/complexity/mnemonics, name overlap), then unreliable
  brute force (MD-index, KOKA). Pseudo-code AST hash is the closest analogue of our source-AST hash.
- Cheap primary features that survive renaming/recompile: instruction (node-kind) multiset, CFG shape (nodes,
  edges, cyclomatic complexity), callee set/names, string and numeric constants. Asm2Vec [S12]-style learned
  embeddings handle obfuscation better but are out of scope (needs training, opaque, no explainable evidence).
- Measured weakness: graph-isomorphism matching drops sharply across optimisation levels [S9 secondary]; i.e.
  structure-only hashes are fragile when the compiler (here: refactoring) reshapes control flow.

## 4. Minifiers/obfuscators: what is erased, what is kept
- Erased: local/param names, whitespace, comments, (optionally) function/class names, member names. Terser keeps
  quoted properties, DOM/builtin property names and anything in `reserved`; `mangle-props` is opt-in and breaks
  reflection-like use [S13]. Flutter `--obfuscate` renames Dart symbols and needs a symbols map [S14]. dart2js
  `--minify` uses a frequency namer (same-frequency names collide in structure) [K, S14 search snippet].
- Kept (always): control-flow structure, literals/constants, string contents, SDK/library API names, call graph
  shape, arity. These are exactly the signals that identify a project-vs-library copy; renaming-resistant by design.
- Takeaway: abstraction levels should be "erase identifiers" first, "erase literals" second, never erase API names
  until the loosest level (they carry most of the identity).

## 5. Dart Kernel: experiment and verdict
Done in /tmp (no repo change). SDK 3.9.4 ships `dart compile kernel` (works, 0.3 s for a tiny program) but NO kernel
text dumper. I obtained pkg/kernel + pkg/_fe_analyzer_shared at tag 3.9.4 (sparse clone of github.com/dart-lang/sdk,
`pub get` works after dropping `resolution: workspace`) and ran `bin/dump.dart` on the dill: text form produced fine.
Main branch of the SDK repo is already 3.15-dev, so the kernel package must be pinned to the exact SDK tag.
Observed desugaring on a 5-line snippet (`dart compile kernel --no-link-platform --no-embed-sources`):
- `for (final x in xs)` -> `synthesized Iterator :sync-for-iterator = xs.iterator; for(; it.moveNext(); ){ final x = it.current ... }`
- `[for (e in l) if (e>1) e*2]` -> block expression with `_GrowableList::<int>(0)`, loop, `if`, `.add(...)`.
- Cascade `sb..write('a')..write('b')` -> `let #t2 = new StringBuffer() in block {#t2.write(..); ..} => #t2`.
- Extension call `'x'.twice()` -> static `a::E|twice("x")`; getter `.length` -> `String::length`; `t += x` -> `t = t.+(x)`.
- Every call is resolved: `xs.{Iterable::iterator}{Iterator<int>}`, with interface-target and inferred signature.
- List literals become `_GrowableList::_literal3<int>(1,2,3)`. String interpolation stays as `"hi ${name} ..."` nodes.
- A library with no `main` fails ("No 'main' method found"): needs a generated stub `main(){}` that imports it. A
  hand-made package_config.json (meta + the package itself) was enough to compile a repo file in 0.3 s.
  The repo has no `.dart_tool/package_config.json` and depends on the Flutter SDK, so `pub get` there is not free.
Pros: for-in, collection-for/if, cascades, `+=`, extension calls, `?.`, tear-offs and string forms collapse into
one canonical shape for free (Type-2/3 equivalents merge without hand-written rules); exact receivers/callees
(project vs library identity is a real resolved reference, not a name guess); inferred `var`/`final`/explicit-type
differences vanish; const evaluation done (`#C3` constants).
Cons: needs a compilable closed world (all imports resolved; Flutter `dart:ui` libraries fail outside the Flutter
engine SDK); error anywhere = no output for dependents (a lint tool must work on broken code); no stable API
(version coupling to exact SDK, `package:kernel` not published for current SDKs; pub.dev `kernel` is 0.3.x, from
Dart 2); tooling dependency we would vendor; lost/blurred positions (desugared nodes get synthetic offsets, comments
and formatting and `// ignore` gone, so findings cannot cite source lines reliably); whole-library granularity
(compiles transitive closure; incremental only via frontend_server); loses sub-expression granularity users
recognise (their loop is no longer a `for-in`); generated/macro/augmentations already applied.
VERDICT: feasible as a research/offline experiment, NOT as the primary pipeline. Keep analyzer AST (resolved with
types when the analysis context is available) as the pipeline, and hand-code the ~10 desugarings that matter
(for-in/while, collection-for/if to loop, cascade to sequence, `+=`, `?.`/`??`, extension-call to static,
interpolation to concat, `a!=null`/`null!=a`, `isEmpty` forms). Optional later HYBRID: a kernel pass on opt-in
(`--deep`) projects to produce a second, resolved-callee hash used only to confirm or reject candidate pairs found
by the AST hash. Kernel can also serve as an oracle in tests: if two snippets have identical kernel text, our
normaliser must give identical hashes (cheap equivalence test-suite).

## 6. What stripping cannot do (honest expectations)
- Catches: whitespace/comment/identifier/literal/type-annotation variants and the syntactic desugar family (Type-1,
  Type-2, most of Type-3 by loose hash plus set similarity).
- Does not catch: algorithmic differences (insertion vs merge sort), different data structures, reordered
  independent statements unless a dependence-aware canonical order is built (costly; do only for adjacent
  pure statements), semantically equal but differently factored code (extract-method/inlining changes block
  boundaries; hence hash every granularity), different APIs that do the same job (needs the catalogue / 08_semantic).
- Loosest levels trade recall for false positives (MD-index lesson): report them as "similar", never "duplicate".
  Never auto-fix off a level looser than L2.

## 7. Comparison of techniques
| Technique | Erases | Cost | False-merge risk | Applicable to Dart source? |
|---|---|---|---|---|
| Exact token hash (whitespace/comments) | layout, comments | very low | ~0 | yes (L0) |
| Identifier alpha-renaming (first-use index / value numbering) | local/param names | low | low (needs scope-correct, keep member/API names) | yes (L1) |
| Literal abstraction | numbers/strings values | low | medium (e.g. `x*2` vs `x*3`) | yes (L2, keep literal multiset as side feature) |
| Operand/commutative sort, comparison flip | operand order | low | very low | yes |
| Syntactic desugar (for-in, cascade, `+=`, `?.`) | surface forms | medium (hand-written rules) | low | yes, via analyzer AST; kernel does it free |
| Type erasure / inference-equal (`var` vs `int`) | annotations | low-medium (needs resolution) | low | yes with resolved AST |
| LLVM FunctionComparator (structural, total order) | types/bitcasts | medium | very low | idea: hash then verify with full compare |
| Linker ICF class refinement (hash + reloc fixed point) | nothing, but identity depends on callees | medium | low | yes: identity of method = body + classes of callees |
| Value numbering / AWZ congruence | variable names, redundant exprs | high | low (conservative) | partial (expression-level only) |
| CFG canonicalisation | block layout/loop forms | medium | medium | yes at statement level (flatten blocks, loop forms) |
| Small prime product / node-kind multiset | order | low | medium-high (bag of kinds) | yes: multiset of node kinds as bucket key |
| MD-index / CFG shape | all content | low | high | only as pre-filter, never as proof |
| Callee-set / API-call set | structure | low | medium | yes, strongest cheap feature; survives minification |
| Call-graph propagation (BinDiff) | n/a, uses neighbours | medium | low | yes: matched pair -> match their callers/callees |
| Kernel (desugared, resolved) | nearly all surface forms | high (compile) | low | experimental / hybrid only |
| Learned embedding (Asm2Vec) | n/a | high (training) | unknown, unexplainable | no |

## 8. Recommended ladder (match strict to loose, per unit at every granularity)
Compute at once per node (line/branch/loop/block/method/class), store all hashes, lookup rounds in this order and
stop for a unit at its first confirmed round (as BinDiff does):
- L0 `exact`: token stream, comments/whitespace stripped. Identity proof. Feeds project-vs-library catalogue.
- L1 `renamed`: L0 + locals/params to first-use indices (`v0,v1`), keep member/API/type names and literals.
- L2 `shape`: L1 + literals abstracted to kind (`#int`,`#str`), desugar rules, commutative sort, type annotations
  dropped. Primary duplicate tier; confirm with full structural compare (FunctionComparator lesson: hash is a filter).
- L3 `calls`: sequence-free feature set: node-kind multiset (SPP-style product or sorted counts) + callee/API set +
  literal multiset + CFG counts. Candidate bucket + Jaccard score; flagged "similar".
- L4 `topology`: CFG/AST skeleton only; pre-filter and ranking, never a verdict.
- Propagation: if two methods match at L0-L2, boost candidates among their callers/callees; ICF-style, a method's
  identity includes the class ids of its callees, so renamed helper chains collapse together.
- Child hashing: roll hashes bottom-up so every sub-block owns all five hashes; report maximal matching region
  (suppress sub-matches inside an already reported parent match).
- Safety: keep `// ignore`, annotations (`@override`, `@pragma`) and async/generator flags in L0-L2 (they change
  meaning, analogous to address-significance and unwind tables).

## Sources
[S1] https://lists.llvm.org/pipermail/llvm-dev/2018-May/123535.html address-significance tables for --icf=safe
[S2] https://discourse.llvm.org/t/rfc-annotating-global-functions-and-variables-to-prevent-icf-during-linking/57905
[S3] https://raw.githubusercontent.com/llvm/llvm-project/main/lld/ELF/ICF.cpp (lld ICF source, fetched)
[S4] https://raw.githubusercontent.com/llvm/llvm-project/main/llvm/lib/Transforms/IPO/MergeFunctions.cpp (fetched)
[S5] https://groups.google.com/g/llvm-dev/c/mJFOYABEyKs  Status of the function merging pass (Rust default)
[S6] https://research.google/pubs/safe-icf-pointer-safe-and-unwinding-aware-identical-code-folding-in-gold/
[S7] https://www.cmi.ac.in/~madhavan/courses/program-analysis-2008/papers/ruthing99-var-equality-sas.pdf (AWZ + normalisation)
[S8] https://www.zynamics.com/bindiff/manual (BinDiff manual; only via search summary, host blocked)
[S9] https://riverloopsecurity.com/blog/2019/11/binary-hashing-intro/ (SPP/MD-index trade-offs; search summary only);
     https://arxiv.org/abs/2112.15337 (BinDiff accuracy drop across -O levels)
[S10] https://raw.githubusercontent.com/joxeankoret/diaphora/master/diaphora.py (heuristics, fetched, partial)
[S11] https://hex-rays.com/blog/plugin-focus-diaphora ; https://fernandodoming.github.io/posts/ast-feature-comparison
[S12] https://www.ieee-security.org/TC/SP2019/SP19-Slides-pdfs/honghui_ding_-_05-Steven_Ding-Asm2Vec_Boosting_Static_Representation_Robustness_for_Binary_Clone_Search_against_Code_Obfuscation_and_Compiler_Optimization_.pdf
[S13] https://github.com/terser/terser (mangle, reserved, keep_quoted)
[S14] https://docs.flutter.dev/deployment/obfuscate ; https://dart.dev/tools/dart-compile
[S15] https://github.com/dart-lang/sdk/tree/3.9.4/pkg/kernel (ast.dart, bin/dump.dart; used in experiment)
