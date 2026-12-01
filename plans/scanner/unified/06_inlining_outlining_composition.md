# 06 - Inlining, outlining and composition: matching code cut up differently

Owner requirement: the same logic is split differently in a project than in the library: (1) library = several
helpers, project = one method; (2) project = several private helpers, library = one method; (3) project method =
composition of two or more utils (A then B). Code: `tool/scanner/lib/src/inline/`, tests `test/inline/` (38 tests),
probe `tool/inline_probe.dart`, wiring `lib/src/inline/WIRING.md`. [K] = from memory, not fetched.

## 1. Research (what transfers, what does not)
- Compiler inlining: Waddell & Dybvig, "Fast and effective procedure inlining" (SAS 1997),
  https://legacy.cs.indiana.edu/~dyb/pubs/inlining.pdf : online, size-bounded, context-sensitive decisions. We copy the
  size budget, not the benefit heuristics (we want equality, not speed). Cooper/Hall/Torczon inlining studies [K].
- Hygiene: Kohlbecker et al. 1986 [K]; Dybvig, Hieb, Bruggeman, "Syntactic abstraction in Scheme",
  https://legacy.cs.indiana.edu/~dyb/pubs/LaSC-5-4-pp295-326.pdf ; Racket expander, https://users.cs.utah.edu/plt/publications/popl16-f.pdf .
  Take-away: rename everything the callee introduces (fresh names), never rename caller names.
- Clones across call boundaries: CI-Detector (ICSE 2024, binaries) treats inlining as a 1-to-n mapping problem,
  https://arxiv.org/abs/2401.05739 . I found no source-level paper that adds inlining to clone detection; this design is
  an engineering synthesis, not a replication.
- Refactoring detection: RefactoringMiner detects Extract/Inline Method by matching statements of the old body with
  the new body plus the callee body, https://github.com/tsantalis/RefactoringMiner ; ICSE'18 paper
  https://arxiv.org/pdf/1704.01544 [K: exact title/algorithm]; AST-diff extension https://arxiv.org/pdf/2403.05939 .
  Same problem as cases 1/2, but with two versions of one code base; we have two code bases and no history.
- Call-graph hashing: Unison hashes a definition from its structure with names excluded and dependencies by hash;
  a cycle gets a hash for the whole cycle plus an index, https://www.unison-lang.org/docs/language-reference/hashes and
  https://www.unison-lang.org/docs/language-reference/literal-hash-references ; general SCC Merkle hashing:
  Helbling, "Directed Graph Hashing", https://arxiv.org/abs/2002.06653 . We use Tarjan SCC [K] only to cut recursion.
- Sub-method matching: Murakami et al., gapped clones via Smith-Waterman statement alignment (ICPC 2013),
  https://ieeexplore.ieee.org/document/6613837 ; LCS/DP over statement windows [K]. We need exact-equal windows, so
  windows + DP, not alignment with gaps.
- Composition: Jha et al., oracle-guided component-based synthesis (ICSE 2010),
  https://www2.eecs.berkeley.edu/Pubs/TechRpts/2010/EECS-2010-15.html : synthesis is SMT-hard; we only check
  "partition into known components", a far smaller problem.

## 2. Design (implemented)
**Call-expanded level.** `levelHashes(fn)` = hashes of the canonical body with callees inlined to depth d (default 2):
level 0 as written, level k all resolvable callees to depth k, plus single-callee partial levels (<=4 callees).
Matching joins project levels with library levels on one hash, so one mechanism covers all three directions:
project L0 == lib Lk>0 (case 1, `libraryInlined`), project Lk>0 == lib L0 (case 2, `projectInlined`), both >0.
Evidence: "matches X after inlining library helper(s) A / project helper(s) B"; caveats list assumptions.
- Resolution: syntactic. Unqualified call -> same owner, then same file top-level, then unique public top-level;
  `Owner.name` static; `recv.name()` only when EVERY same-named member is an extension member and exactly one
  exists (`unique-name`, caveat). Hook `FnIndex.resolver` for analyzer-resolved mode.
- Inlining forms: expression body at any position; multi-statement body at `return f()`, `final x = f()`, `f();`, and
  at any other position by HOISTING its statements before the enclosing statement when everything evaluated earlier
  in that statement is pure and the call is unconditional (not under `?:`, `&&`, `||`, `??`, closures, cascades).
  Hoisted value form needs exactly one trailing `return`.
- Hygiene: callee locals/closure params renamed `_i<N>_x`; params substituted when the argument is pure (any use
  count) or used once; impure or assigned params go to temps `final _i<N>_p = arg;` in call order; impure arg in
  expression form is allowed only when used once outside a closure, with caveat `evaluation order assumed`. Parentheses
  are inserted/removed by analyzer `Precedence`, so `a - b` into `x * p` gets parens and redundant ones are stripped
  before hashing. Omitted optionals take their default text (no constant folding, see limits).
- Extension members: explicit receiver parameter `self` (implicit `this`/members rewritten to `self.m`), so a
  receiver call and a flat top-level function hash alike. Parameters are reordered by first use before hashing.
- Bounds: depth 2, budget 800 normalised tokens (stops, flags `budgetHit`), memoised per (fn, depth). Recursion: any
  callee in a Tarjan SCC or self-loop is never inlined (Unison would hash the cycle as a unit; we cut).
- Peepholes in canonical form: trailing `final x = e; return x;` -> `return e;`; unneeded parens stripped.
**Composition** (`CompositionFinder`): project statement list (level 0 or helpers-inlined level 1), windows of 1..6
consecutive top-level statements, each valid only if it has no await/break/continue, return only as the final
statement of the function, writes no outer variable, and has <=1 live-out variable (or ends in `return`). Window
text = `void f(inputs-by-first-use) { stmts; return out; }`, hashed like a library member (all lib levels). DP over
end index maximises covered tokens. Dataflow: window i feeds i+1 when its output is an input of i+1; chaining is refused
(still reported as separate calls, note "not chained") when the intermediate is used outside the next window or in glue
statements. Proposal: nested call `lib(…)`/`a.utilA().utilB()` or sequential `final x = call;`. Score = coverage x
fidelity (1.0 direct, 0.9 library-inlined or project-inlined, 0.8 with caveats).

## 3. Measured results
**Library composites** (`dart run tool/inline_probe.dart lib lib`): 296 of 1647 members (18.0%) have at least one
resolvable library callee (205 of 341 private fns are single-caller helpers). Examples: mapRange<=lerp+inverseLerp,
isNearDuplicate<=textSimilarity, compressSpaces<=removeConsecutiveSpaces, endsWithPunctuation<=endsWithAny,
removeEndNullable<=removeEnd, sortedFolded<=foldedCompare, toSlugWithMaxLength<=toSlug, lastChars<=substringSafe,
jsonDecodeToMap<=toMapStringDynamic, extractKeyphrases<=tokenize/idf/score/rank. (18% includes a few false
resolutions, e.g. constructor-like `CommonRandom(...)`.)
**Equals hand-flat?** `test/inline/inline_flat_test.dart`: 6 real composites (mapRange, isNearDuplicate,
compressSpaces, removeEndNullable, endsWithPunctuation, sortedFolded) equal a hand-written flat version at level >0,
plus 7 synthetic checks (hygiene, temps, depth, hoist, recursion cut, budget). All six differ from the library body at level 0. Not verified:
the other 4 listed above (no flat version written). `toSlugWithMaxLength` is refused (callee has several returns).
**20 snippets** (`snippets_test.dart`, tiny library; 12 positives, 1 direct control, 7 negatives): case 1
libraryInlined 3/3; case 2 projectInlined 2/2 (private helper function and private helper METHOD via `this`); case 3
chained composition 2/2 (`swapped`, 3-window `threeStep`), unchained with note 2/2 (intermediate used elsewhere /
glue statement), sub-method inside a bigger body 1/1, whole-body match on a library composite 2/2; control direct
1/1. Negatives correctly unmatched 6/7: near-miss constant, near-miss operator, recursion, unresolved external
helper, impure source, and `digits` (`RegExp(r'\d+')` vs `r'\s+'`; it WOULD false-match under the stock
literal-abstracting `exactHash`, which is why the local hasher keeps literals raw). The 7th, `clampIt`, is a known
miss: equal semantics to `clampUnit` but the helper has two returns bound to a variable. Result 19/20 as labelled
(positives found 12/12 incl. the library-composite ones; 1 documented miss, 0 false positives).
**Real projects (read-only)** vs saropa_dart_utils/lib, min 8 tokens, depth 2:
| project | fns | private | single-caller private | direct | extra only after inlining | sub-method / composition |
|---|---|---|---|---|---|---|
| saropa_lints/lib | 7462 | 2539 | 1817 (24% of fns) | 5 | 0 | 9 / 1 (0 chained) |
| saropa_drift_advisor/lib | 408 | 155 | 31 | 0 | 0 | 2 / 0 |
| saropa_dart_utils/lib vs itself | 1647 | 341 | 205 | 60 | 0 (all were `a` delegating to `b`) | n/a |
| saropa_lints vs itself (min 12) | 7462 | 2539 | 1817 | 506 | 4 (2 distinct pairs) | n/a |
Honest reading: the machinery works on constructed and on real library code, but on these two projects it
found NO extra library matches; overlap with the library is small to begin with (5 and 0 direct). Internal to
saropa_lints it adds 4 matches on top of 506 direct ones (<1%). The 10 sub-method/composition hits in lints are
candidates, not verified (e.g. `return t.nullIfEmpty();`). Runtime: lints 7462 fns, depth 2 + compose = 21 s.

## 4. Honest limits
- Syntactic resolution: `x.foo()` is guessed to be the unique extension member `foo`; a user class method of the
  same name elsewhere is only ruled out inside the indexed code. Needs the resolved mode before auto-fix.
- No constant folding / dead-code removal: omitted optionals leave `null != null` residue, so a hand-flat version
  that dropped it will not match (`lastChars` vs `substringSafe`). No lambda beta-reduction: a callee that calls a
  function-typed parameter with a closure argument is refused (`stableSortBy`).
- Multi-return callees only inline at `return f()`; bound to a variable they are refused (needs labelled blocks or
  a result temp + control-flow rewrite). Async/generator callees refused. Callee `this` outside extensions untouched.
- A human may bind a multi-use pure argument to a temp or write `final t = a; return t.b();` as `return a.b();`; we
  hash one canonical shape only (first-use param order, substitution, trailing-return peephole). Exact-equal only.
- Windows need <=1 live-out variable and top-level statements; loops/branches are atomic statements. Compositions
  that interleave two utils' statements (a different cut-up of the same dataflow) are not found.
- Hoisting is refused whenever earlier siblings contain any call, so `foo(x) + sumList(y)` is not expanded.
- Equal hash = same program text modulo renaming, parens, parameter order; it is not proof of equivalence (plan 04
  L2-L5 still apply). Evidence caveats cap the label at REVIEW.

## 5. Recommended integration with the unified index
1. Index every library member under its level-0 AND level-1/2 hashes (the `libMap` join); store `inlined` ids so a hit
   reads "matches X after inlining helper Y". Project side: hash level 0 and level 1 only (level 2 grows fast), skip
   fns under 12 tokens, never inline recursive SCC members.
2. Treat `libraryInlined`/`projectInlined` hits as REVIEW until resolved mode confirms every `unique-name` call;
   `direct` stays as is. Feed `Expander` into plan 04 L1 for the round trip (same substitution rules).
3. Run `CompositionFinder` lazily, only for project functions with >=4 statements and when level 0/1 whole-body
   lookup missed; surface results as separate "compose" findings with coverage and the chain/unchained note.
4. Replace `NormalizerHasher` by the unified alpha-invariant hash when it lands; keep literals raw (the stock `exactHash`
   abstracts string literals, which makes `'x'`/`'y'` collide and floods window matching with false positives).
5. Biggest next wins: lambda beta-reduction, a result-temp encoding for multi-return callees, analyzer-resolved
   `FnIndex.resolver`, and dropping `null != null`-style residue with a tiny constant folder.
