# 10 - Evaluating library matching (does project code duplicate saropa_dart_utils?)

Status: harness built in `tool/scanner/bench/` (`inject_lib`, `score_lib`, `label`, `calibrate`), baselined
against the current hand-written catalog (`scan`). `libmatch` (lib/src/libmatch/) is scored the moment the
command exists. Companion: `09_evaluation.md` (clone detector), `plans/scanner/ARCHITECTURE.md`.

## 1. Why a separate benchmark

`09_evaluation.md` measures clone detection (project code vs project code). The thing the owner cares most
about is different: **project code that re-implements something this library already ships** (so the fix is
`s.capitalize()` plus an import). That needs ground truth per library member, a "what should the replacement
look like" check, and a safety-tier calibration, none of which the clone benchmark has.

## 2. Corpus (`bench/bin/inject_lib.dart`, deterministic per `--seed`)

1. Parse `lib/` (syntactic only), collect public members: extension methods/getters, static methods, top-level
   functions. Pure Dart only: file imports no Flutter; body references no private (`_x`) name, no sibling
   library member, no import-prefixed or non-core type, no `await`/generators. `src/lib_denylist.txt` holds
   members that still failed `dart analyze` when re-implemented standalone (regenerate with
   `--verify --update-denylist`; the corpus must analyze with 0 errors so every case is real, compilable code).
2. Select 150 members spread over library areas (round robin; string/list/map/datetime/num/iterable/int/double/json
   get 3 per round, the long tail 1): ~15 each for the big areas, plus 1-7 for each of ~17 other areas.
3. Canonicalise each member into a standalone project function (`this` -> receiver parameter, implicit-`this`
   members prefixed, `$x` interpolations kept valid). Then apply ONE operator per case (16 cases per operator,
   fewer when an operator is rarely applicable), each case in its own region of a generated file under
   `corpus/lib/<operator>/cases_N.dart`. The project code never imports the library.

| Operator | Clone type | Expectation | What changes |
|---|---|---|---|
| `exact` | T1 | match | verbatim body as a top-level function with the receiver as first parameter |
| `reformat` | T1 | match | token layout only (newlines, indentation); token sequence identical |
| `comments` | T1 | match | doc, block and line comments inserted |
| `rename` | T2 | match | receiver, parameters and locals renamed |
| `wrap_helper` | T3 | match | different function name, parameters reordered/made positional |
| `inline_site` | T3 | match | body inlined into a bigger host function (statements + result variable); expression/single-return and void bodies only |
| `reorder_indep` | T3 | match | two adjacent independent local declarations swapped |
| `idiom_variant` | T4 | match | `any/every/where().toList()/map().toList()` <-> loop / fold / collection-for; ternary <-> if-return |
| `combo` | T3 | match | rename + reformat + comments + wrap_helper |
| `literal_changed` | T2 | diverge | one int/double/string literal changed (library behaviour differs) |
| `guard_removed` | T3 | diverge | first early-return guard removed (library behaviour differs) |

Decoys (100, each must produce no finding): `decoy_name_clash` (40: a custom class with a method of the same
name and signature but unrelated body, plus a call site), `decoy_flip2` (40: the member with two semantic
flips such as `isEmpty`<->`isNotEmpty`, `first`<->`last`, `<=`<->`>=`, `any`<->`every`; one flip plus a literal
change when only one is available), `decoy_partial` (20: the first half of the body followed by a different
return value).

`truth.json` per entry: `{id, kind: dup|decoy, operator, type, expect: match|diverge|none, file, startLine,
endLine, member {id, kind, container, name, getter, category, onType, libFile, libLine}, import, expectedCall}`.
`expectedCall` is the replacement expression for the duplicated region using the project's own variable names:
`text.capitalize()`, `Cls.fn(a, n: b)` (named arguments keep the library's labels), `fn(a)`, `recv.getter`,
or for a void inline `recv.m(args);`.

## 3. Scoring (`bench/bin/score_lib.dart`)

```
dart run bench/bin/inject_lib.dart --out /tmp/libbench --seed 1 --lib ../../lib [--verify]
dart run bench/bin/score_lib.dart  --dir /tmp/libbench [--detector both|libmatch|scan]
      [--cmd 'saropa_scan libmatch --format json {root}'] [--exe build/saropa_scan]
      [--gate recall=0.5,call=0.8,decoy-precision=0.95,critical=0,time=120,recall.rename=0.7] [--json r.json]
```

The default libmatch command is `<exe> libmatch --format json <corpus>`; `<exe>` is `--exe`,
`$SAROPA_SCAN_EXE`, or `dart run bin/saropa_scan.dart` (slow: compile once with
`dart compile exe bin/saropa_scan.dart -o build/saropa_scan`). `--cmd` replaces the whole command line
(`{root}` is the corpus root, appended when absent). `--detector both` also scores the catalog `scan --format
json --all` for comparison; a detector that does not start is reported as NOT AVAILABLE, not as zero.
`bench/bin/oracle_lib.dart` is a perfect (or `--sloppy`) fake detector for testing the harness itself.

Expected output schema (that of `scan --format json`; extra fields are optional but scored when present):
`findings[]` with `file`, `range.startLine/endLine`, `member` (`<lib file>#<Container.name>`), `similarity`,
`diverges` or `divergences[]`, `fix.safety` (`safe|review|unsafe`), `fix.edits[].newText`, `fix.addImports[]`.
Without `member`, the right member is inferred from `addImports` containing the member's library file.

Matching: a finding belongs to an entry when it is in the same file and its line range overlaps the entry's
region. Metrics:

| Metric | Definition |
|---|---|
| located | some finding overlaps a `match` entry |
| recall (member-correct) | the finding names the right member (`member` equal, or suggested import is the member's file); headline number |
| call-correct | among member-correct, a suggested edit equals `expectedCall` modulo whitespace, a leading `return`/`=>`/`final x =` and a trailing `;` |
| diverge flagged | `diverge` entries reported and not `safe` (or marked `diverges`) |
| decoy precision | 1 - decoys with any overlapping finding / decoys; split by decoy kind |
| finding precision | findings overlapping a duplicate / all findings (there is no other code in the corpus) |
| tier calibration | per `safe` / `review` tier: share of best findings with the right member (and call) |
| CRITICAL | a `safe` finding that is wrong: safe on a decoy, safe on a `diverge` entry (not marked `diverges`), safe with the wrong call, or safe naming a different member (reported as "suspect": the library has overlapping members, e.g. `countFalse` vs `countWhere`, so triage before blaming the detector) |
| time | wall seconds of the detector command; findings count |

Per-operator and per-type tables, per-library-area member recall, `misses_lib_<detector>.txt` (entries without a
member-correct finding), `--json`, and `--gate` (exit 1 on failure, 2 when the primary detector is unavailable).
Keys: `recall`, `located`, `call`, `decoy-precision`, `precision`, `diverge`, `critical`, `critical-definite`,
`time`, `recall.<operator>`. T4 (`idiom_variant`) is reported, never gated.

Read differences under ~15 points as noise (16 cases per operator); average seeds 1-3 for gating.

## 4. Baseline: what the hand-written catalog already catches

`saropa_scan scan --format json --all --no-log --no-cache` on the corpus, seeds 1 and 2 (numbers from the final
harness are in section 6). The catalog is a few dozen hand-written rules covering a small fraction of the
~440 pure-Dart members, so it can only catch the members it has a rule for, and only in the exact syntactic
shape the rule expects. The result motivates libmatch: the catalog recovers well under a fifth of injected
library duplication (including verbatim copies), more often matches a different (overlapping) member than the
right one, and a handful of decoys and `safe` findings are wrong.

## 5. Precision labelling and threshold calibration

`bench/bin/label.dart` runs a detector (default `scan`; `--detector libmatch`) over real repositories
(`saropa_lints`, `saropa_drift_advisor`; read-only), samples findings stratified by tier x similarity bucket x size
bucket (seeded, one per stratum round-robin) and writes `OUT.json` + `OUT.md`: per finding `{finding, snippet,
verdict}` plus reason, note, tier, similarity, size, replacement, import and a content signature. Fill the
`verdict` (`accept`, `accept-edit`, `real-but-skip`, `false`; reasons: boilerplate, getter-chain, test-fixture,
generated, intentionally-parallel, wrong-member, wrong-params, behaviour-differs, other). `--carry old.json` carries
verdicts forward by signature, `--from-json repo=findings.json` skips running the detector.

`bench/bin/calibrate.dart ws1.json ws2.md ...` reads JSON or Markdown worksheets and prints raw / actionable /
strict precision with Wilson 95% intervals by similarity bucket, size bucket and tier, the lowest-precision rules,
reason-code counts, cumulative tables ("findings at or above threshold t") and a recommended minimum similarity
and minimum size reaching `--target` (default 0.9, `--min-n` 10), and Cohen's kappa when two reviewers labelled
the same findings (needs >= 0.6). Workflow: label 100, calibrate, set thresholds, re-label only changed findings.

## 6. Measured

Catalog `scan --all` (compiled exe, 144 behaviour-preserving cases, 32 diverge, 100 decoys; seed 1 / seed 2):

| Metric | seed 1 | seed 2 |
|---|---|---|
| located (any finding on the region) | 30% | 35% |
| recall, right member | 11% | 23% |
| call text correct (of all cases) | 8% | 11% |
| `exact` copies, right member | 0% | 25% |
| T4 idiom variants, right member | 25% | 19% |
| diverge cases flagged | 9 of 32 | 6 of 32 |
| decoys flagged (false positives) | 12% (10 of 40 `flip2`, 1 `name_clash`) | 15% (15 of 40 `flip2`) |
| `safe` findings that are wrong | 3 (all wrong-member suspects) | 4 (3 definite) |

Conclusion: the catalog finds roughly one in seven to one in five injected library duplications, and even a
verbatim copy only about one time in eight (it has rules for a few dozen of ~440 members). Its location hits are
mostly a different rule firing inside the region. libmatch has to lift member-correct recall on `exact`/`reformat`/
`comments`/`rename` toward 90%+ (they are the gateable T1/T2 cells), keep decoy false positives and `safe`
errors near zero, and flag `literal_changed`/`guard_removed` as `review` with a divergence note.
Suggested initial gates for libmatch: `recall.exact=0.9,recall.reformat=0.9,recall.comments=0.9,recall.rename=0.8,
decoy-precision=0.95,critical-definite=0,diverge=0.7`; T3/T4 soft, tracked only.
