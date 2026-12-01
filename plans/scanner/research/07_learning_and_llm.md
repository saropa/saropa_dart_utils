# 07 - Learning, embeddings and the role of LLMs (honest assessment)

Scope: what is worth building into saropa_scan, when, and which seams to leave now.
Evidence tags: [W] = confirmed by web search this session, [K] = from prior knowledge, not re-verified (treat as approximate).
Context: ARCHITECTURE.md (Finding, catalog, `.saropa_scan/history/`, fix safety ladder), dupes/03 and 04.

## 0. Bottom line
- v1: no learning, no LLM dependency. Build the *data* (decision log, cluster hash, structured evidence) so v2/v3 are possible.
- v2: local feedback calibration (tiny, deterministic, explainable) + optional LLM "wording" roles through a provider interface.
- v3: rule mining from accepted fixes (Getafix-style) feeding a human-reviewed "suggest new util" queue. Neural embeddings only if a measured recall gap justifies it.
- Invariant for everything learned: it may change ORDERING, THRESHOLDS, WORDING and PROPOSALS. It may never change what is auto-applied. Auto-apply stays gated by the deterministic ladder (parse, analyze, type/receiver check, tests/dry-run, import safety).

## 1. (a) Local feedback loop
What to record (append-only, per project, `.saropa_scan/feedback.jsonl`; no source text, only hashes and numbers):
`{ts, ruleId, kind, clusterHash|matchHash, action: accept|reject|snooze|ignore-inline|fix-applied|fix-reverted, confidence, features:{statements, occurrences, similarity, safety}, ctxHash}`
Signals ranked by trust: fix-applied-and-kept (strong +) > accept (+) > fix-reverted/undo (strong -) > reject (-) > snooze (weak -, "not now") > inline ignore (rule-level -, intent unclear).
Models (all closed-form, no cloud, no training infra):
1. Per-rule confidence: Beta-Bernoulli. Prior Beta(a0,b0) set from the catalog's hand `confidence` with pseudo-count n0 (e.g. 8), so shipped confidence = prior mean. Posterior mean after k accepts, m rejects = (a0+k)/(a0+b0+k+m). Show the lower credible bound for gating, mean for display. Snooze decays (half-life 30 days) instead of counting.
2. Per-project vs global: hierarchical shrinkage. Project estimate shrinks toward the user-global estimate (stored in user config dir), which shrinks toward the catalog prior. Never ship a pooled cross-user model in v1/v2 (privacy, no telemetry).
3. Clone thresholds (similarity, min statements, min occurrences): do NOT fit a model. Use a 1-D logistic regression or simply an isotonic/"precision at threshold" table over the logged `similarity`/`statements` of accepted vs rejected clusters, and move the default threshold only to the smallest value keeping empirical precision >= target (e.g. 0.8) with n >= 20 decisions. Else leave defaults. Hard floors/ceilings from dupes/03 are never crossed.
4. Safety is not learned: a rule marked `review` stays `review` however many accepts it gets. Only a human edit of the catalog promotes safety.
Honest limits: sparse data (a project may produce tens of decisions per rule), selection bias (users only act on what is shown first), non-stationarity (code changes). Mitigation: cap adjustment to +/-0.15 of prior, require n >= 5 before any shift, always display "adjusted from X by N decisions", and provide `saropa_scan feedback reset`.
Value: fewer repeat false positives (biggest practical win; rejected hash is also suppressed outright, which needs no statistics), and rank order in the VS Code tree.

## 2. (b) Learned embeddings / neural clone detectors
Numbers we can stand behind:
- SourcererCC-style token detectors: strong on Type-1/2, "poor recall for MT3 and WT3/T4" by its own paper [W]; 250+ MLOC BigCloneBench run took >4.5 days in one comparison [W].
- Oreo (Siamese DNN + metrics + IR): targets Type-1..strong Type-3, advantage is below 70% syntactic similarity [W]; it needs a trained model and a Java-centric feature extractor. Not portable to Dart without retraining. No per-type table verified [W gap].
- CodeBERT/GraphCodeBERT/code2vec/ASTNN: reported F1 on BigCloneBench ~0.95-0.99 [K] but this is widely criticised: the benchmark's pair sampling and shared functionality across train/test inflate scores; F1 drops sharply on unseen functionalities/projects (generalisation studies, e.g. Sonnekalb et al. 2022; Krinke/Ragkhitwetsagul-style cross-benchmark checks) [K]. Cross-language: GPT-3.5 F1 0.877 vs CodeBERT 0.663 in one preliminary study [W]; GPT-4 > GPT-3.5 on all clone types but "low effectiveness" on Type-4 [W].
- Model size/cost [K]: CodeBERT ~125M params (~500 MB fp32, ~125 MB int8); GraphCodeBERT same plus data-flow graph extraction (language-specific, no Dart front end); UniXcoder ~125M; code2vec ~350 MB, Java-only AST paths; ASTNN needs a per-language AST parser and training. CPU embedding of a 100-token function ~10-50 ms in ONNX int8 => 100k functions ~ 20-80 min CPU; fine for nightly, bad for scan-on-save.
- Dart feasibility: no Dart-trained clone model exists (Dart is low-resource in CodeSearchNet/BigCloneBench; both are Java/C/Python-heavy) [K]. Offline in Dart means onnxruntime via dart:ffi (native binaries per OS/arch, ~10-30 MB, plus tokenizer re-implementation in Dart) or a Python sidecar (torch/onnx, pip install, process mgmt). Both break "dart run saropa_scan" zero-install and add a supply-chain surface.
- Our actual problem is narrower than generic clone detection: (1) match against a CLOSED catalog of ~hundreds of util patterns, which AST templates + normalization solve exactly with explainable output; (2) repeated-code clusters inside one project, where Type-2/3 via winnowing + structHash + edit-distance-on-tokens (03_fuzzy_tuning) already hits the cases a human can act on. Type-4 (same behaviour, different structure) is exactly where neural also fails and where "one-for-one" extraction (04) needs a verifiable equivalence anyway; an embedding gives no proof of safe replacement.
Verdict: NOT worth it for v1 or v2. Revisit only if the eval set (section 6) shows a recall gap on Type-3 clusters that humans accepted and winnowing missed. If ever: cheap, non-neural alternatives first (token TF-IDF / MinHash-LSH over normalized k-grams, identifier-subtoken bag, call-graph-callee set Jaccard), as pure-Dart candidate generators. Neural only as an opt-in reranker via sidecar, never as the gate.

## 3. (c) LLM roles: worth it, safe only if optional
Ranked by value/risk (all produce TEXT or PROPOSALS attached to a Finding/Cluster; none produce applied edits):
1. Naming: extracted function, parameters, extension on type. Low risk (renames are checked by analyzer for clashes). High perceived value.
2. Doc comments for a proposed util (dartdoc, examples). Verified by `dart doc`/analyzer parse, example snippets compiled in the test step.
3. "Why is this a duplicate" explanation for a cluster; PR description draft summarising findings, with counts taken from deterministic data (LLM only phrases them; numbers injected, not generated).
4. Proposed util signature for review (generalising the varying positions into parameters). Must be re-derived/validated by the deterministic anti-unification (section 5): the LLM may suggest names/types, the hole structure comes from the algorithm.
5. Test-case generation for a proposed util: run through `dart test` in a scratch dir; keep only passing tests that also pass on the ORIGINAL duplicated code (differential check). Failing = discarded, never shown as authoritative.
6. Triage of low-confidence findings: yields a sort key/hint ("likely intentional: platform-specific") shown as advice; never suppresses a finding and never raises its safety. Lowest value, highest hallucination risk; ship last.
Guardrails (contract for the `Assistant` seam):
- Never auto-apply: LLM text enters only `Finding.assist.*` fields; any `fix.edits` still come from the catalog/rewriter and pass the ladder. A proposal that includes code becomes a candidate that runs: parse -> analyzer (no new errors) -> unchanged tests / dry-run diff -> user confirm.
- Redaction before send: send normalized snippets (canonical tokens or the snippet with string literals, comments and non-public identifiers optionally masked), plus the minimum context; secret scan (entropy + key regexes) blocks the request; per-project `llm.allow: [naming, docs, explain]` and `llm.send_source: none|normalized|raw` in saropa_scan.yaml; default `none`.
- Offline fallback: every role has a deterministic template answer (name from the most frequent callee/verb + receiver type, doc from catalog notes, explanation from diff-of-tokens). The feature degrades, never errors; `--no-llm` and CI default is off.
- Determinism/caching: key = sha256(role | promptVersion | modelId | clusterHash | redactionMode). Store output in `.saropa_scan/assist_cache/`; same cluster => same text across runs and machines (shareable if committed). Temperature 0, structured JSON output with schema validation; reject and fall back on invalid output. Re-ask only on key change.
- Cost controls: opt-in per role, max N calls/run, only for findings above a value threshold or cluster size, batch by cluster not by occurrence, show an estimate before running (`--llm-budget`), cache first. A cluster of 40 occurrences costs one call.
- Prompt-injection: source is untrusted; fence it as data, never grant tools to the model, ignore instructions found in snippets, validate output against schema, strip URLs/markdown links from displayed text.
Delivery without shipping a key:
- VS Code: `vscode.lm.selectChatModels()` + `sendRequest` uses the user's own Copilot/other provider with the user's consent prompt and quotas; the extension (not the CLI) calls it and hands text back to the CLI via `saropa_scan assist --import-json` or writes straight into the assist cache. Handle: no models available, consent denied, rate limit => fallback. Model identity is part of the cache key. [K: API shipped in VS Code 1.90+; verify current surface at implementation.]
- Claude Code / agent hosts: expose the scanner's deterministic output (JSON findings with `assist` request stubs) and let the host agent fill them; i.e. the CLI emits `assist-requests.jsonl` (id, role, redacted payload, schema) and ingests `assist-responses.jsonl`. This is a file protocol, so it works with any agent, an MCP tool, or a human. A thin MCP server wrapping `scan/fix --dry-run` is a natural later step.
- CLI standalone: only if the user sets their own env key/endpoint (incl. local Ollama); never bundled.

## 4. (d) Mining accepted fixes -> new catalog rules (Getafix-style)
Getafix (Bader, Scott, Pradel, Chandra, OOPSLA 2019): learn fix patterns from past human fixes by hierarchical clustering of edit pairs with anti-unification (holes where edits differ), yielding a tree of progressively more abstract patterns; it ranks and applies the top one and deployed at Facebook for Infer null-dereference and Sapienz crashes [W]. Its key lesson: engineers can validate only a single suggestion, so precision of the top candidate matters more than recall [W]. I did not verify an acceptance-rate number [W gap].
Our version, offline and tiny:
1. Source data: every `fix-applied-and-kept` event stores a before/after pair as normalized ASTs (local only, `.saropa_scan/learn/pairs/`, hashed ids, opt-in `learn.store_pairs`). Pairs include human-authored refactors found via `git log -p` on files touched (optional import path), not only scanner fixes.
2. Anti-unify: compute least general generalisation of two before-trees (variables where subtrees differ, repeated subtrees share one hole) and of the matching after-trees with the same hole mapping. Cluster by LGG size/depth, keep a pattern only if >= 3 distinct occurrences across >= 2 files and the mapping is a function (every after-hole bound in before).
3. Output is a CANDIDATE catalog entry in the existing schema (`pattern` with $N holes, `replacement`, `confidence` = prior only, `safety: review`) written to `.saropa_scan/proposed_rules/*.json` with example pairs. Human promotes it by PR into the catalog; the ladder re-verifies on the corpus.
4. Link to "suggest new utils for saropa_dart_utils": a mined pattern that has no existing util = a util gap. Aggregate across projects locally (user-run `saropa_scan suggest-utils --from <project1,project2>`): rank by occurrences x projects x lines saved; attach name/signature/doc/test via section 3 roles; emit an issue/PR draft for saropa_dart_utils. The same cluster hash used for caching identifies it across runs.
Risks: overgeneralised patterns (need negative corpus: must not match code in the corpus whose after-state differs), semantic non-equivalence (types, null-safety, evaluation order: keep these as the verification ladder's job), tiny data. Expect useful yield mostly from the project owner's own repeated idioms, i.e. the "should be a util" queue, not wholesale auto-discovered rewrites.

## 5. Staged recommendation and seams
v1 (ship): no model, no network. Leave these seams NOW (cheap, hard to retrofit):
- Stable `clusterHash` / `matchHash` (sha of canonical tokens + ruleId) on every Finding and cluster; used for suppressions, baselines, feedback and LLM cache.
- `Finding.confidence` split into `priorConfidence` (catalog) and `confidence` (displayed); `Finding.evidence` (features: similarity, statements, occurrences, token-diff) so calibration and explanation have inputs.
- `feedback` event schema + append-only store written by CLI/extension for accept/reject/snooze/undo (even if unused in v1); extend `history/` records with finding hashes.
- `Assistant` interface (`name`, `docs`, `explain`, `signature`, `tests`, each `(request)->Future<Result?>`), default `TemplateAssistant` (deterministic). `Finding.assist` optional map. File protocol `assist-requests/responses.jsonl`.
- `Redactor` module and `llm:` config block (default off) even before any provider exists.
- `CandidateGenerator` interface in clones/ (winnowing now; MinHash or embeddings could plug in), and `Scorer` interface (identity now; calibrated later).
- Keep before/after pair capture behind the fixer (WS-C): `oldText` already exists in the contract; also persist normalized before/after AST on apply, opt-in.
- Versioned `catalogHash` and `promptVersion` in all cache keys.
v2: Beta-Bernoulli per-rule calibration + project/user shrinkage + exact-hash suppression of rejected items; threshold advice table; `vscode.lm` provider for naming, docs, explanation, PR draft; assist cache; `--llm-budget`; show provenance chips ("adjusted", "AI-suggested name"). Ship the LLM-free version of each first, since templated names are often acceptable.
v3: anti-unification miner producing proposed rules and the util-gap report; LLM signature/test drafts verified differentially; triage hints. MinHash/LSH candidate generator if Type-3 recall eval demands. Neural reranker sidecar only with a measured win.

## 6. (e) Evaluation methodology
- Gold set first, from our own data: label ~200-400 findings and clusters across >= 5 real Dart/Flutter repos (incl. this one), stratified by rule and clone type, double-labelled with disagreement tracked. Store as fixtures in the scanner test tree (hashes + minimal snippets).
- Metrics: precision@k per rule and for the top-k shown, accept-rate in the field, undo-rate (fix reverted within N days), recall on seeded clones (mutation benchmark: take real functions, apply Type-1/2/3 edits with known ground truth, as in BigCloneBench's mutation-style tools), time/memory per 100k LOC. For LLM text: schema-valid rate, analyzer-clean rate for code, human blind A/B vs template, cache hit rate, tokens/run.
- Splits: split by PROJECT (leave-one-project-out), never by random pair; BigCloneBench's weakness is exactly leakage across shared functionalities, which inflates neural scores [K]. Report with confidence intervals (bootstrap) since n is small.
- Calibration: reliability diagram and Brier score of displayed confidence vs actual accept; require improvement over the static prior on held-out projects, else do not ship the adjustment. Replay historical feedback logs offline (counterfactual replay) before enabling.
- Safety gates: any learned component must show zero regressions in the "never auto-apply unsafe" tests; a mutation test suite that injects hostile model output (wrong types, shadowed names, prompt-injection strings) must be rejected by the ladder.
- Ablations: with/without calibration, with/without each LLM role; kill switch per component in config; weekly drift check (accept-rate by rule) once telemetry-free local stats exist.

## Sources
- Getafix: https://arxiv.org/abs/1902.06111 ; https://engineering.fb.com/2018/11/06/developer-tools/getafix-how-facebook-tools-learn-to-fix-bugs/
- Oreo: https://arxiv.org/pdf/1806.05837.pdf ; SourcererCC: https://arxiv.org/pdf/1512.06448
- LLM clone detection: https://arxiv.org/abs/2407.02402 ; https://arxiv.org/html/2405.01553v1 ; https://arxiv.org/pdf/2408.04430v2
- BERT NN clone detection scalability: https://ar5iv.labs.arxiv.org/html/2309.02182
