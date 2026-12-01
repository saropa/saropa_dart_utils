# 01 Prior art: clone detectors and automated refactoring tools
Method note: written from domain knowledge (papers/docs named inline); live web verification was NOT done.
Numbers marked ~ are from the cited papers/docs as remembered; re-verify before quoting externally.
## Part A. Clone detectors
### jscpd (MIT) - github.com/kucherenko/jscpd
- Does well: 150+ languages via Prism tokenizer; zero-config CLI; JSON/HTML/SARIF/badge reports; CI threshold.
- Algorithm: tokenize, Rabin-Karp rolling hash over min-token windows (default 50 tokens / 5 lines), store in map, extend matches.
- Scale: single-threaded Node; fine to ~1M LOC, slow/memory heavy beyond.
- UX: `jscpd src --min-tokens 50 --threshold 5`; HTML report; `.jscpd.json`.
- Complaints: token-level only (no AST), many false positives on boilerplate/imports/generated code, weak Type-3, ignore-pattern fiddling.
- STEAL: dead-simple CI gate (`--threshold`, exit code) + multiple report formats.  AVOID: raw-token windows with no syntactic boundary.
### PMD CPD (BSD) - pmd.github.io (CPD docs)
- Does well: language-specific lexers, stable, Maven/Gradle/Ant integration, `--ignore-literals/--ignore-identifiers`.
- Algorithm: Karp-Rabin string matching over token stream, min tokens (default 100). Type-1/2 only.
- Scale: handles multi-MLOC Java in minutes; memory is the limit.
- Complaints: no Type-3; huge min-token default hides small dupes; suppression via comments `// CPD-OFF`.
- STEAL: `CPD-OFF/ON` suppression markers + literal/identifier-ignoring switches as named modes.  AVOID: only offering token windows.
### SonarQube / SonarCloud duplications (LGPL community / commercial) - docs.sonarsource.com
- Does well: duplication as a quality-gate metric (% duplicated lines/blocks) on new code; trend over time.
- Algorithm: token-based block detection (10 statements / ~100 tokens, 100 for Java), whole-file index per project via clone index in analysis; Type-1/2.
- UX: dashboard with duplicated-line density, "new code" period, PR decoration.
- Complaints: cannot tune thresholds per language easily, counts generated/test code, blocks PRs for trivial repeats, no fix offered.
- STEAL: "new code only" gating (diff vs baseline) so legacy debt does not block adoption.  AVOID: metric-only output with no action.
### NiCad (research, free for research) - Roy and Cordy, ICPC 2008; NiCad6
- Does well: high precision/recall for Type-1/2/3 via pretty-print + normalise + LCS on lines; "blind renaming" & "abstraction" flags.
- Algorithm: TXL parse to extract functions/blocks, pretty-print, apply transformations (filter comments, rename, abstract literals), compare with line-LCS and a % dissimilarity threshold (e.g. 30%).
- Scale: pairwise within size buckets; ~MLOC OK but slow (hours on Linux kernel-scale).
- Complaints: TXL dependency, heavy install, output XML.
- STEAL: graduated normalisation levels (exact -> blind-rename -> abstract-literals) with a % dissimilarity knob = exactly our Type-1/2/3 ladder.  AVOID: O(n^2) LCS on everything.
### SourcererCC (research, Apache-ish) - Sajnani et al., ICSE 2016
- Does well: scalable Type-3 on 100 MLOC (IJaDataset ~250 MLOC in hours on one box).
- Algorithm: bag-of-tokens overlap similarity; inverted index with prefix filtering (only index the rarest tokens in a bag) + sub-block filtering; verify with overlap >= theta (~0.7-0.8).
- Complaints: ignores order (false positives on shuffled tokens), research-grade tooling.
- STEAL: prefix filtering on rarest tokens (global frequency ordering) for candidate generation.  AVOID: bag-only verification; verify with order-aware step.
### Deckard (research, BSD-ish) - Jiang et al., ICSE 2007
- Algorithm: parse tree -> characteristic vectors (counts of node types in subtree) -> LSH clustering -> find similar vectors; handles Type-3 / reordered statements.
- Complaints: many false positives from count-only vectors, slow tree extraction, unmaintained, language front-ends brittle.
- STEAL: AST-subtree node-type count vectors as a cheap near-miss pre-filter (works on analyzer ASTs).  AVOID: using vectors as final verdict.
### CloneWorks (research) - Svajlenko and Roy, ICSE 2017
- Does well: scalable (~250 MLOC IJaDataset in <1 day on a workstation) with configurable normalisation pipeline (per-language rules) feeding SourcererCC-style index.
- Algorithm: user-declared pre-processing pipeline (flexible), prefix-filter index, verification by token overlap/edit distance.
- STEAL: config-declared normalisation "profiles" (not hard-coded) so users can trade precision/recall.  AVOID: batch-only, no incremental mode.
### CCFinder / CCFinderX (Kamiya et al., TSE 2002; free binary)
- Algorithm: lexical transform + parameter replacement (identifiers -> `$p`) then suffix tree for maximal matches; reports clone pairs and classes. ~Handles MLOC.
- Complaints: Windows GUI (Gemini viewer), closed/legacy, token-only.
- STEAL: parameterised-match (p-match) idea = our `$0,$1` positional renaming; "clone classes" (groups) not just pairs, plus scatter plot visualisation.  AVOID: pair-only reporting.
### Simian (commercial, free for OSS)
- Algorithm: line-based after whitespace/comment normalisation, threshold in lines (default 6); fast, simple, many languages.
- Complaints: textual only, misses renamed variables unless flags; license friction.
- STEAL: nothing algorithmic; but its "thresholds in lines" mental model is what users understand.  AVOID: line-only comparison.
### IntelliJ duplicates + extract method mining (Apache core; IDE commercial)
- Does well: structural PSI-based "Locate duplicates" with options (distinguish variables/fields/literals/methods); Extract Method dialog auto-detects other occurrences ("Replace similar code fragments") and computes parameters/returns.
- Algorithm: PSI tree matching with canonical-form hashing of fragments; data-flow analysis to find inputs/outputs of selection.
- Complaints: IDE-bound, per-file index only, "Analyze > Locate Duplicates" is slow, no CI.
- STEAL: parameter/return inference by data flow when materialising a clone class into a helper (we need this for "should be a util" proposals).  AVOID: only offering UI-driven, one-at-a-time workflow.
## Part B. Refactoring, migration and fix tools
### Sourcegraph Batch Changes (proprietary, paid)
- Does well: declarative YAML spec (search query + steps run in containers) -> PRs on hundreds of repos with a tracking UI.
- Complaints: need Sourcegraph server, container runtime, steps are shell scripts (no semantic safety), review fatigue.
- STEAL: "campaign" view tracking each target's state (found, diff ready, PR open, merged).  AVOID: shell-script transforms without verification.
### Dart Code Metrics / DCM (commercial since 2023; old OSS MIT archived) - dcm.dev
- Does well: Dart/Flutter-specific rules, `check-unused-code`, `check-unused-files`, `analyze` rules with autofix (`fix`), metrics, `calculate-metrics`; CI-friendly HTML/Code Climate/SARIF reports.
- Complaints: moved to paid licence (OSS fork `dart_code_linter`); per-seat cost; slow on big monorepos; no clone-to-util mining.
- STEAL: baseline file plus per-rule severity config in `analysis_options.yaml`-style.  AVOID: closed-source licensing for the core fix engine.
### dart analyzer / `dart fix` (BSD) - dart.dev/tools/dart-fix
- Does well: first-class resolved AST, quick-fix producers, data-driven fixes (`fix_data.yaml` shipped inside packages: `transforms` for rename/add parameter/replace expression with import handling), bulk `dart fix --apply`, `--dry-run`.
- Complaints: data-driven fixes limited (no arbitrary expression templates with holes beyond a few forms), no cross-file clone logic, analyzer API churn (`analyzer` major versions break plugins; new plugin system 2024+).
- STEAL: emit our catalog as BOTH our CLI rules AND optional `fix_data.yaml` / analyzer-plugin quick fixes so users get IDE fixes free; follow `--dry-run`/`--apply` UX.  AVOID: depending on unstable internal analyzer APIs; pin range.
### OpenRewrite (Apache 2 core; some recipes proprietary Moderne) - docs.openrewrite.org
- Does well: Lossless Semantic Trees (LST) preserve formatting; recipes composable in YAML; huge recipe catalogue (Spring/Java upgrades); type-attributed matching; Moderne scales across repos.
- Complaints: LST memory use, large-repo build cost, recipe errors need Maven/Gradle build, some good recipes paywalled.
- STEAL: formatting-preserving edits (minimal text edits at node ranges) + recipe = declarative template w/ preconditions.  AVOID: requiring a full build to transform.
### Rector (MIT, PHP) - getrector.com
- Does well: PHP AST rules with sets (e.g. PHP 8.x upgrade), dry-run diff, `--clear-cache`, type-aware via PHPStan.
- Complaints: can be aggressive; needs manual review; slow cold start; rule conflicts.
- STEAL: "sets" (opt-in bundles by level, e.g. `safe`, `modernize`) and `--dry-run` diff default.  AVOID: rules that silently change semantics without a safety tier.
### jscodeshift (MIT, Facebook) - github.com/facebook/jscodeshift
- Does well: codemods as JS programs over recast AST; recast preserves style; parallel workers; huge ecosystem (React codemods).
- Complaints: imperative, hard to test, unsafe by default, no resolution of types.
- STEAL: per-file worker parallelism + fixtures-in/out test convention (`__testfixtures__`).  AVOID: imperative-only transforms.
### Copilot / LLM refactor agents (proprietary) - GitHub Copilot agent mode, Cursor, Claude Code
- Does well: flexible, understands intent, can write the helper + rewrite call sites + tests in one go.
- Complaints: non-deterministic, hallucinated APIs, partial coverage, cost, context window limits across big repos, "plausible but subtly wrong" diffs.
- STEAL: use LLM only for last mile (naming a proposed util, docs, ambiguous review-tier items) over deterministic, verified candidates.  AVOID: LLM as the detector or sole verifier.
### Google ClangMR / Rosie (Google papers) - "Large-Scale Automated Refactoring Using ClangMR" (ICSME 2013); "Lessons from Building Static Analysis Tools at Google"/ "Software Engineering at Google" ch. on LSCs
- Does well: map-reduce over Clang ASTs for whole-codebase rewrites; Rosie splits an LSC into small shards, each tested and reviewed by owners, auto-submitted if CI passes.
- Scale: Google-wide (millions of files); thousands of changes per week.
- Complaints: needs enormous infra; owner review latency.
- STEAL: shard fixes into small, independently testable commits grouped by owner/dir; run project tests per shard.  AVOID: one mega-diff.
### Facebook Getafix / Sapienz-style learned fixes - "Getafix: Learning to Fix Bugs Automatically" (OOPSLA 2019); SapFix (Facebook)
- Does well: learns fix patterns from past human fixes via hierarchical anti-unification of AST edit pairs; ranks by frequency; suggests to developers; ~half of suggestions accepted internally.
- Algorithm: AST diff -> edit scripts -> cluster -> abstract with holes (anti-unification) -> match & rank (context specificity).
- STEAL: anti-unification of N clone instances to derive the template with holes = how to AUTO-GENERATE catalog patterns from repeated code.  AVOID: opaque ranking; keep explainable (show the N examples).
## Comparison table
| Tool | Level | Types | Algorithm | Scale | Fix? | Licence |
|---|---|---|---|---|---|---|
| jscpd | token | 1-2 | Rabin-Karp window | ~1 MLOC | no | MIT |
| PMD CPD | token | 1-2 | Karp-Rabin | multi-MLOC | no | BSD |
| Sonar | token/stmt | 1-2 | block index | large | no | LGPL/comm |
| NiCad | pretty-printed block | 1-3 | LCS % | MLOC slow | no | research |
| SourcererCC | bag of tokens | 1-3 | inverted idx prefix filter | 100 MLOC | no | research |
| Deckard | AST vectors | 1-3 | LSH | ~MLOC | no | research |
| CloneWorks | token + profiles | 1-3 | prefix idx | 250 MLOC | no | research |
| CCFinderX | token | 1-2(p-match) | suffix tree | MLOC | no | free bin |
| Simian | line | 1 | line hash | MLOC | no | comm |
| IntelliJ | PSI | 1-3 | tree match | per project | extract method | comm IDE |
| Batch Changes | n/a | n/a | search+script | 1000s repos | PRs | comm |
| DCM | AST | rules | analyzer | project | yes | comm |
| dart fix | resolved AST | rules | producers/fix_data | project | yes | BSD |
| OpenRewrite | LST typed | recipes | visitor | multi-repo | yes | Apache/comm |
| Rector | PHP AST | rules | visitors | project | yes | MIT |
| jscodeshift | AST | codemods | recast | project | yes | MIT |
| Getafix | AST edits | learned | anti-unification | FB-wide | suggest | internal |
| LLM agents | text | any | LLM | context-bound | yes | comm |
## What would make saropa_scan clearly better
1. Combine what nobody combines: clone detection (CPD/NiCad class) AND catalog-based migration AND "should be a util" proposals in one finding model; existing tools do detect OR fix, never close the loop.
2. Target = a known util library: match against curated catalog first (deterministic, high precision), clones only as secondary discovery; no tool uses a canonical destination.
3. Dart-aware: AST via analyzer (not tokens), understands extensions, null-safety, `?.`/`??` idioms, Flutter widgets; none of the generic detectors do. Ship generated-code/`*.g.dart`/`*.freezed.dart` excludes by default.
4. Tiered fix safety (safe/review/unsafe), `--dry-run` default, minimal-range edits preserving formatting, import insertion, then `dart analyze` + optional `dart test` verification per shard (Rosie style) with auto-revert of a failing shard.
5. Graduated normalisation ladder (NiCad/CloneWorks profiles): exact -> rename-blind -> literal-abstract -> near-miss (winnowing + SourcererCC prefix filter + order-aware verify). Report the level on every finding.
6. Anti-unification (Getafix) over clone classes to auto-propose catalog entries and helper signatures with parameter/return inference (IntelliJ extract method), showing all N instances.
7. Incremental and "new code only": content-hash cache per file, `--changed-since`, baseline file (Sonar new-code, DCM baseline) so adoption on legacy repos is painless.
8. Clone classes, not pairs (CCFinder) with ranking by (instances x size x churn x file spread); suppress boilerplate (imports, `copyWith`, `toString`, `==`/`hashCode`, test setup).
9. Emit SARIF + `fix_data.yaml`/analyzer-plugin quick fixes so IDE and CI integrate with zero extra tooling; explainable output (why matched, which rule, which examples).
10. LLM only optional, last-mile (naming, docs, review-tier triage), never the detector or verifier.
## Sources (by name)
jscpd GitHub README; PMD docs "Copy/Paste Detector"; SonarQube docs "Narrowing the focus: duplications"; Roy and Cordy "NiCad" (ICPC 2008); Sajnani et al. "SourcererCC" (ICSE 2016); Jiang et al. "DECKARD" (ICSE 2007); Svajlenko and Roy "CloneWorks" (ICSE 2017); Kamiya et al. "CCFinder" (TSE 2002); Simian site (harukizaemon.com/simian); JetBrains help "Locate duplicates", "Extract Method"; Sourcegraph docs "Batch Changes"; dcm.dev docs; dart.dev "dart fix" and "Using data-driven fixes"; docs.openrewrite.org; getrector.com; github.com/facebook/jscodeshift; Wright et al. "Large-Scale Automated Refactoring Using ClangMR" (ICSM 2013); Winters et al. "Software Engineering at Google" (LSC chapter); Bader et al. "Getafix" (OOPSLA 2019); Marginean et al. "SapFix" (ICSE-SEIP 2019).
