# Corpus testing (real packages)

Runs the compiled scanner over ~34 pinned pub.dev package sources, statically (nothing is built or executed).

```
dart compile exe bin/saropa_scan.dart -o $WORK/saropa_scan
dart run corpus/fetch_corpus.dart $WORK/corpus                 # pinned in corpus.yaml, kept outside the repo
dart run corpus/run_corpus.dart --exe $WORK/saropa_scan --corpus $WORK/corpus \
  --catalog assets/catalog --out $WORK/res [--timeout 300] [--max-kloc 100] [--parallel 3] [--only a,b]
```

`results.json` has per package: LOC, exit code, wall ms, crash flag (exit >= 2, timeout, uncaught exception,
or `error` events) and stderr tail; the per-package `*.scan.json` / `*.dupes.json` are the raw reports.
Exit 1 if any crash. Note: `dupes` has no `--no-log`, so it writes `.saropa_scan/` inside each corpus dir.
See `plans/scanner/research/13_corpus_testing.md` for the plan and baseline numbers.
