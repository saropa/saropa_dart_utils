# 03 Clone-detection and similarity-hashing literature for hierarchical, error-tolerant matching
Scope: owner idea = hash every unit of logic (line, branch, loop, block, method, children) after compiler-style stripping; one lookup finds in-project repeats AND project-vs-library duplicates.
Method/verification note: 2026-12 web verification via WebSearch (abstracts/snippets). WebFetch was BLOCKED (arxiv.org, usask.ca, uwaterloo.ca not in the session network allowlist), so full-paper numbers could not be read. Claims from memory are tagged [K]; claims confirmed by a search snippet are tagged [V]. Numbers tagged [K] must be re-checked before quoting externally.
Corrections to research/01_prior_art.md: SourcererCC scale is "250 MLOC in 4.5 days on one 4-core/12 GB box" [V], not "hours"; CloneWorks is ~250 MLOC in ~4 h on a quad-core/10 GB box [V]; Deckard is NOT only count vectors (it is vectors + LSH, tree-based, evaluated on Linux kernel and JDK [V]).

## 1. Sources (all searched; URL = what was found)
1. Baxter et al., "Clone Detection Using Abstract Syntax Trees", ICSM 1998 [V bib]: https://bibtex.github.io/ICSM-1998-BaxterYMSB.html . Subtree partitioning by hash buckets, then compare within bucket; near-miss over arbitrary fragments, not only whole functions. Exact hash scheme [K]: hash subtree, compare similarity in same bucket, then generalise (sequences of statements).
2. Jiang, Misherghi, Su, Glondu, "DECKARD", ICSE 2007 [V]: https://www.cs.ucdavis.edu/~su/publications/icse07.pdf . Subtrees -> numeric vectors -> LSH clustering; beats CloneDR scalability, CP-Miner clone count.
3. Kamiya, Kusumoto, Inoue, "CCFinder", TSE 28(7) 2002 [V]: https://sel.ist.osaka-u.ac.jp/lab-db/betuzuri/archive/1104/1104.pdf . Lex -> transformation (type/variable/constant identifiers -> special token) -> suffix-tree match. Parameter replacement = our positional renaming.
4. Koschke, Falke, Frenzel, "Clone Detection Using Abstract Syntax Suffix Trees", WCRE 2006 [V]: https://bibtex.github.io/WCRE-2006-KoschkeFF.html . Serialise AST in preorder, suffix tree; quality close to AST matching, speed close to token tools (ESE 2008 follow-up, https://link.springer.com/doi/10.1007/s10664-008-9073-9).
5. Roy, Cordy, "NiCad", ICPC 2008 [V]: https://www.cs.usask.ca/~croy/papers/2008/RC_ICPC08_NICAD.pdf . Agile-parsing pretty-print splits statements to lines, normalise/filter, line-LCS with % dissimilarity threshold.
6. Sajnani et al., "SourcererCC", ICSE 2016 [V]: https://arxiv.org/abs/1512.06448 . Bag-of-tokens, partial inverted index with token-order prefix filter, live similarity upper bound; 250 MLOC / 4.5 days / one machine.
7. Svajlenko, Roy, "CloneWorks", ICSE 2017 companion [V]: https://clones.usask.ca/pubfiles/articles/SvajlenkoCloneWorksICSE2017Poster.pdf . User-controlled normalisation/transformation input builder; block/function/file granularity; Java, C, C#.
8. Saini et al., "Oreo: Detection of Clones in the Twilight Zone", FSE 2018 [V]: https://arxiv.org/pdf/1806.05837 . Metrics + IR + ML siamese net; much better recall than peers below 70% syntactic similarity.
9. Schleimer, Wilkerson, Aiken, "Winnowing" (MOSS), SIGMOD 2003 [V]: https://www.cs.princeton.edu/courses/archive/spring05/cos598E/bib/p76-schleimer.pdf . k-gram hashes, pick min per window w; guarantee: any match >= k+w-1 tokens yields a shared fingerprint; density ~2/(w+1).
10. Prechelt, Malpohl, Philippsen, "JPlag", JUCS 2002 [V]: https://www.jucs.org/jucs_8_11/finding_plagiarisms_among_a.html . Canonical token strings + Greedy String Tiling; >90% of 77 plagiarisms found. Sim [K] (Gitchell/Tran 1999): token-string alignment; not searched.
11. Broder, "Identifying and Filtering Near-Duplicate Documents", CPM 2000 [V]: https://www.cs.princeton.edu/courses/archive/spr05/cos598E/bib/CPM%202000.pdf . Shingles -> set; P(min-hash equal) = Jaccard; fixed-size sketches (min over k permutations).
12. Shervashidze et al., "Weisfeiler-Lehman Graph Kernels", JMLR 2011 [V]: https://www.jmlr.org/papers/v12/shervashidze11a.html . Iterative relabel node = hash(own label + neighbour labels); kernel = count matching labels across rounds; linear in edges x rounds.
13. Falleri et al., "GumTree", ASE 2014 [V]: https://www.labri.fr/perso/xblanc/data/papers/ASE14.pdf . Top-down: greedy match of isomorphic subtrees by hash with min-height; bottom-up: match containers by dice of already-mapped descendants; ~quadratic.
14. Fluri et al., "Change Distilling" (ChangeDistiller), TSE 33(11) 2007 [V]: https://dblp.dagstuhl.de/rec/journals/tse/FluriWPG07.html . Chawathe-style matching: leaves by string similarity, inner nodes by shared-leaf ratio; 35 change types.
15. Pawlik, Augsten, "Tree edit distance: Robust and memory-efficient" (APTED), Inf. Syst. 2016 [V]: https://github.com/DatabaseGroup/apted . Optimal all-path strategy; worst case cubic time, quadratic memory [K for exponents; Zhang-Shasha 1989 is O(n^2 * depth^2) [K]].
16. Oliver, Cheng, Chen, "TLSH", CTC 2013 [V]: https://documents.trendmicro.com/assets/wp/wp-locality-sensitive-hash.pdf . Byte-level k-skip-gram digest; ssdeep = context-triggered piecewise hash (edit distance between digests); sdhash = Bloom-filter feature digest [K].
17. Svajlenko, Roy, "Evaluating Clone Detection Tools with BigCloneBench", ICSME 2015 [V]: https://clones.usask.ca/pubfiles/articles/SvajlenkoEvaluatingToolsICSME2015.pdf . Ten tools; strong recall T1/T2 and high-similarity T3, weak at low syntactic similarity. Roy/Cordy benchmarks survey: https://www.cs.usask.ca/~croy/papers/2018/SANER2018/RoyCordySANER2018MIP.pdf
18. Ueda et al., "On Detection of Gapped Code Clones using Gap Locations", APSEC 2002 [V]: https://sel.ist.osaka-u.ac.jp/lab-db/betuzuri/archive/376/376.pdf . Gapped clone = shared runs separated by a non-matching gap; found by post-processing exact-run output.
Also: Bellon et al. TSE 2007 tool comparison https://plg.uwaterloo.ca/~migod/846/papers/bellon-tse07.pdf [V link].

## 2. Clone types: literature vs our ladder
| Literature type | Definition | Our abstraction level (ladder) |
|---|---|---|
| T1 | identical modulo whitespace/comments | L0 hash of stripped canonical token/AST text |
| T2 | + renamed identifiers, changed literals/types | L1 rename-blind (alpha-normalised, positional `$n`), L2 literal-abstract (CCFinder parameter replacement, NiCad blind rename) |
| T3 | + added/removed/changed statements ("gapped") | L3 shape-only hash (hole-shape) for same structure; near-miss via descendant-set similarity |
| T4 | same behaviour, different syntax | OUT of scope for hashing; catalog idioms (known equivalent forms) are our only T4 lever |
BigCloneBench splits T3 by syntactic similarity bands (very-strong / strong / moderate / weak-T3-T4 [K: 90-100/70-90/50-70/0-50%]) [V that bands exist, K for exact cut-offs]. Our ladder is orthogonal: each level is a normalisation profile (CloneWorks idea), and every finding reports its level.

## 3. Published numbers (what could be verified)
- Scale [V]: SourcererCC 250 MLOC / 4.5 days / 1 box; CloneWorks 250 MLOC / ~4 h / 4 cores 10 GB; Deckard ran on Linux kernel + JDK (2007 hardware).
- Recall by type [K, not re-verified; fetch blocked]: modern token/AST tools ~100% T1, ~95-100% T2, high 80s-90s for very-strong/strong T3, falling to single digits-20s for weak T3/T4 (ICSME 2015 / SourcererCC / CloneWorks tables). Qualitative trend [V]: strong at T1/T2/high-similarity T3, weak below ~70% similarity; Oreo claims much better there [V] but via ML, not hashing.
- Precision: usually manual sampling of ~100 pairs per tool, reported ~90%+ for SourcererCC/CloneWorks [K]. BigCloneBench is function-level and Java-only; label noise and "semantic" clones inflate T4 counts [K].
- Plagiarism tools: JPlag >90% of 77 disguised plagiarisms [V]; winnowing offers a provable detection guarantee (>= k+w-1 tokens) [V].
- Take-away: nobody claims T4 via hashing; the 50-70% band is where bag/set methods (SourcererCC, our MinHash) work and below 50% only learned models (Oreo) help.

## 4. Similarity / fuzzy hash families vs "Merkle tree of normalised nodes"
| Technique | Contributes | Fit | Verdict |
|---|---|---|---|
| Exact Merkle hash per node (CloneDR/GumTree top-down) | O(1) T1/T2 lookup at every level; subtree identity | native | KEEP (core) |
| MinHash/LSH over multiset of descendant-subtree hashes (Broder) | Jaccard estimate, sublinear candidate retrieval, tolerant to ONE differing child | excellent: features are already hashes, no re-tokenising | KEEP (T3 candidates) |
| Child-hash multiset Jaccard computed bottom-up (exact) | similarity(parent) from children; exact verifier of MinHash | native (WL-style) | KEEP |
| Weisfeiler-Lehman subtree kernel | Round-r label = hash(label, sorted child labels) = our Merkle hash; kernel = histogram intersection across rounds | it IS our scheme; WL histogram over all depths = feature set for MinHash | KEEP as the theory + feature definition (multi-depth) |
| SimHash [K: Charikar 2002] | 64-bit fingerprint, Hamming radius search | weighted bag only; single bit-flip noise from one child small but unbounded; poor for tiny nodes | SKIP (MinHash gives Jaccard directly, better calibrated) |
| Winnowing (MOSS) over statement-hash sequence | guaranteed detection of runs >= k+w-1 statements; sequence windows | great for "window of N statements inside bigger blocks" | KEEP (sequence layer) |
| SourcererCC prefix filter on rarest feature | cheap exact-threshold candidate gen from inverted index; rare-first ordering fights skew | alternative to LSH when threshold is fixed (>= 0.7) | KEEP as option/early filter; bag-only order blindness must be verified |
| Deckard count vectors + LSH | cheap shape pre-filter | weaker than descendant-hash sets (types only, no identity) | SKIP as primary; maybe cheap size/type prefilter |
| ssdeep / TLSH / sdhash | byte-level digests for malware/files | wrong unit: comparing bytes of text ignores structure; tiny functions yield garbage; digests need min length (~50-256 B) [K] | SKIP |
| Suffix-tree (CCFinder, Koschke) | maximal exact token/AST-sequence repeats | great for T1/T2 maximal extent but heavy memory; hash index gets same with windows | SKIP (use hash+winnowing, borrow "parameterised match" idea) |
| NiCad pretty-print + line LCS | readable, explainable verification; % threshold | quadratic if used for search | KEEP as verifier only |
| JPlag Greedy String Tiling | order-aware multi-block overlap measure | good verifier for reordered/gapped blocks | KEEP optional verifier |
| GumTree (hash match + bottom-up dice) | node mapping, move detection, explanation of the diff | our dice = descendant-set overlap; reuse algorithm for "show differences" UI | KEEP for explaining pairs |
| ChangeDistiller leaf-sim + inner-node shared-leaf ratio | same as dice on leaves | historical precursor | SKIP (GumTree covers) |
| APTED / Zhang-Shasha TED | exact edit distance, gold verifier | cubic-ish, memory quadratic: only for candidate pairs, small trees (< ~200 nodes) [K] | KEEP verifier-only, budget-capped |
| Oreo / ML (siamese) | twilight-zone recall | not deterministic, heavy training | SKIP (maybe future research) |

## 5. Bottom-up error tolerance: why it works and its bounds
- Node n has children c1..ck with exact Merkle hashes h(ci). Define F(n) = multiset of h over ALL descendants (WL: all rounds). sim(a,b) = |F(a) ∩ F(b)| / |F(a) ∪ F(b)| (multiset Jaccard).
- One differing leaf: it changes h along its root path (depth d nodes) but every other subtree hash survives. For a block with m descendants, sim ~ (m-d)/(m+d). Error is proportional to the PATH, not the tree: a 40-node method with one changed leaf at depth 4 scores ~0.82. This is exactly the wanted property and is what Baxter/Deckard/GumTree approximate with different tools.
- Computable bottom-up: F(n) = union of F(ci) plus own hash; MinHash sketches merge by element-wise min (sketch(n) = min over children sketches and own hash). One pass, O(nodes x k) (k ~ 64-128 permutations) [K sizes], no per-pair work.
- Weakness: small nodes (< ~6 descendants) have degenerate sets; one change kills similarity. Use size floor (see pitfalls) and the exact hash for them.
- Ordering lost in sets: add parent-child edge info by including (h(child), position-class) or hashing pairs of adjacent siblings (2-shingles of child hashes) as extra features to restore order sensitivity; or accept and verify with LCS.
- Child-order permutations (commutative operands, reordered statements): the set ignores order, so reorder-tolerance is free (Deckard/SourcererCC property) but needs verification to avoid shuffled false positives.

## 6. Sequence and partial overlap (windows inside bigger blocks)
- Unit = ordered statement list of a block with per-statement Merkle hash s1..sn. Index every window of length N (N in {3,5,8}) as hash(s_i..s_i+N-1): this is rolling k-gram over statement hashes (CPD/jscpd do it over tokens; we do it over normalised statements, so boundaries are syntactic).
- Winnowing the window hashes (pick min per w windows) bounds index size to ~2/(w+1) of windows with a detection guarantee for any shared run >= N+w-1 statements [V].
- Maximal extension: after a window hit, extend left/right while statements keep matching (Baxter's "sequence generalisation" [K]); report maximal run, not N-windows.
- Gapped (Type-3) via skip-grams: hash (s_i, s_i+2, s_i+3) etc. (TLSH k-skip idea [V], used here at statement level) or post-process adjacent exact runs separated by <= g statements (Ueda gap-location approach [V]). Cheapest: merge neighbouring clone runs with gap <= max(2, 20% of run).
- Subsumption (clone-of-clone): a method clone class makes all its child-block and window classes redundant. Keep a parent pointer: suppress child class C if every instance of C lies inside instances of a parent class with the same instance count; report only maximal classes (CCFinder reports classes not pairs [K]). Children whose class is LARGER than the parent's (fragment repeated elsewhere too) remain and are the interesting "extract helper" cases.

## 7. Unified layered pipeline for saropa_scan
1. Parse (analyzer AST) -> canonical tree per unit; strip comments/formatting/annotations that are non-semantic, optional generated-code skip.
2. Per node, per ladder level L in {L0 exact, L1 rename-blind, L2 literal-abstract, L3 shape}: Merkle hash h_L(n) = H(kind, own-normalised-payload_L, [h_L(children)] ordered; commutative ops sorted). Store (h_L, node-id, file, range, size, depth).
3. Exact lookup: bucket by (L, h): bucket size > 1 = T1/T2 class at that level, at every granularity (expression, statement, branch, loop, block, method, class). Cheap and O(n).
4. Sequence index: window/winnow hashes of statement runs (section 6).
5. T3 candidates: for nodes with size >= S_min and no exact twin: sketch(n) = MinHash over F(n) at L1; LSH bands (e.g. 32 bands x 4 rows or tuned to threshold 0.7 [K]) -> candidate pairs. Or SourcererCC prefix index if a fixed threshold is configured.
6. Verify (cheap -> costly, early exit): exact multiset Jaccard from F sets; then statement-level LCS / GST (order-aware, NiCad-style) with threshold; then APTED only for small residual tree pairs when the UI needs an edit script; GumTree-style mapping to render the diff.
7. Cluster: union-find on verified pairs by transitivity limited by min-edge threshold (avoid chaining: use complete-link-ish check or cap diameter); then maximal-subsumption pruning (section 6); rank by instances x size x spread.
8. Same index serves project-vs-library: library members (utils, packages, SDK snippets) are indexed as ROOTS tagged `origin=library` with their own hashes at the same levels; a project node whose bucket/LSH hit contains a library root yields "reimplements X"; no extra algorithm, only a tag and a rule "library root present in class => propose replace by call". Cross-package generics: index library after the same normalisation, signature as parameters (holes).
9. Catalog: a catalog pattern with holes (`$a`, `$b`) is compiled to a HOLE-SHAPE hash: Merkle hash where each hole node contributes a fixed wildcard token (same as L3 for the holed subtree) while the rest uses L1/L2. Matching = look up shape hash then bind holes by unification; patterns with alternative forms (T4 idioms) compile to several hashes pointing at one rule. Auto-derivation: anti-unify a verified clone class to propose catalog entries (Getafix idea in 01_prior_art).
10. Incremental: node hashes are per-file content-addressed; re-index only changed files; buckets are append/remove; baseline file for "new code only".

## 8. Top pitfalls reported in the literature
1. Over-merging small nodes: tiny subtrees (getters, `x != null`, literals) hash-collide semantically; BigCloneBench/Bellon-style evaluations and every tool set min size (CPD 100 tokens, Sonar 10 statements, SourcererCC min tokens, GumTree min-height [V]). Enforce size AND structure floors per level; never report leaf/expression-level classes unless catalog-matched.
2. Boilerplate and generated code (imports, `copyWith`, `==`/`hashCode`, `toString`, JSON, test setup, `*.g.dart`): dominate counts and swamp reports (known false-positive source for jscpd/Sonar [K]; Bellon found many "clones" not worth refactoring [K]). Pre-filter, down-weight, bucket-level allowlist.
3. Hash-bucket / token skew: frequent features make LSH buckets and inverted-index postings enormous (reason SourcererCC orders tokens by global rarity and indexes only the prefix [V]). Weight features by IDF, drop features occurring in > X% of nodes (the same stop-hash idea as stop-words), cap bucket verification count.
4. Order-blind bag/set matching: SourcererCC and Deckard report false positives from shuffled structure [K]; always follow with an order-aware verify (LCS/GST/TED) before reporting T3.
5. Pair explosion and chaining: reporting pairs (not classes) and transitive clustering merges unrelated code into giant classes; CCFinder-style classes plus subsumption pruning, and cap class diameter. Also: nested reporting (method + all its blocks) multiplies findings 5-10x if subsumption is skipped.
6. (extra) Type-4 promises: no hashing method delivers; benchmark labels for weak T3/T4 are noisy [K]. Do not market it; use catalog idioms instead.

## 9. Open questions / next verification (blocked here)
- Fetch Table of recall by type from ICSME 2015 and SourcererCC/CloneWorks papers (need clones.usask.ca, arxiv.org allowlisted).
- Confirm CloneDR hash/similarity thresholds (Baxter paper full text), Deckard LSH parameters and minimum vector-size defaults.
- Empirically choose S_min, k (sketch size), band shape and L3 definition on a Dart corpus (see dupes/09_evaluation.md and dupes/03_fuzzy_tuning.md).
