# Clone-detector injection benchmark

Measures recall of `CloneRunner` by planting mutated copies of real Dart code and checking they are found.
Design and metrics: `plans/scanner/dupes/09_evaluation.md`.

```
cd tool/scanner
dart run bench/bin/inject.dart --out /tmp/bench1 --seed 1 --per-op 12
dart run bench/bin/score.dart  --dir /tmp/bench1 [--gate T1=0.95,T2=0.85 --max-decoy-fp 0.05 --json r.json]
```

- `inject.dart` reads source roots (default: saropa_lints, saropa_drift_advisor, this repo's `lib`; override
  with `--roots name=dir,name=dir`), writes `baseline/` (pristine), `corpus/` (injected, appended at file
  end so existing lines never move) and `truth.json`. Same seed gives the same corpus.
- `score.dart` runs the detector (default `minStatements 6`, `minOccurrences 2`, `similarity 0.85`) on
  `corpus/` and `baseline/`, prints recall by operator, clone type and granularity, decoy false
  positives and background drift, and writes `misses.txt`. Exit code 1 when a `--gate` fails.
- Outcomes: `found` (cluster covers >= 50% of injected lines and includes the source), `partial`
  (includes the source but covers less), `misattr` (clustered with something else), `miss`.
- Operators live in `src/mutators.dart` (`operators` list); add one by appending an `Operator`.
- Cells hold ~12 samples; treat differences under ~20 points as noise.

## Library-duplication benchmark (project code that re-implements saropa_dart_utils)

Design, metrics and baseline: `plans/scanner/dupes/10_library_match_eval.md`.

```
dart run bench/bin/inject_lib.dart --out /tmp/libbench --seed 1 --lib ../../lib [--verify]
dart run bench/bin/score_lib.dart  --dir /tmp/libbench --exe build/saropa_scan [--detector both|libmatch|scan] \
    [--cmd 'saropa_scan libmatch --format json {root}'] [--gate recall=0.5,critical=0] [--json r.json]
dart run bench/bin/label.dart      --out /tmp/ws1 --n 100 [--detector scan|libmatch]   # worksheet to label
dart run bench/bin/calibrate.dart  /tmp/ws1.json [more.md ...] --target 0.9           # precision by bucket
```

`oracle_lib.dart` is a fake detector for self-testing (`--cmd 'dart run bench/bin/oracle_lib.dart {root}'`).
`src/libmembers.dart` extracts members and holds the mutation operators; `src/detector_io.dart` runs a
detector command and parses its JSON; `src/lib_denylist.txt` lists members that cannot be re-implemented
standalone (refresh with `inject_lib.dart --verify --update-denylist`).

### ULF / candidate-provider benchmark (see `plans/scanner/unified/07_ulf_benchmark.md`)

```
dart run bench/bin/inject_lib.dart --out /tmp/lball --seed 1 --lib ../../lib --members 500 --per-op 500   # every usable member
dart run bench/bin/inject_human.dart --out /tmp/hb --lib ../../lib        # 40 hand-written re-implementations (bench/human/cases.dart.txt)
dart run bench/bin/score_lib.dart --dir D --detector libmatch --label ulf --cmd 'build/saropa_scan libmatch --format json --lib ../../lib --candidates ulf --no-cache --no-catalog-dedupe {root}'
dart run bench/bin/score_lib.dart --dir D --detector scan --label catalog --scan-args '--no-lib-match' --exe build/saropa_scan
dart run bench/bin/compare_lib.dart --dir D --engines kgram,ulf,both,catalog --index libindex.json [--explain stderr.txt]   # recall by area/operator, triage, never-found queue
dart run bench/bin/score.dart --dir /tmp/bench1 --engine classic|ulf1|ulf2 [--ulf-min-tokens 20]       # clone injection with the ULF detector glue
```
