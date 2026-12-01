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
