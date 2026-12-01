# Wiring the catalog verifier (for the owners of cli.dart / scan.dart / config.dart)

Code lives in `lib/src/verify/` (import `package:saropa_scan/src/verify/verify.dart`).
Nothing outside this directory was edited.

## 1. `saropa_scan catalog --verify`

In the `catalog` command, add flags `--verify` and `--verify-batch-size` (default 40), then:

```dart
import '../verify/verify.dart';

if (results['verify'] == true) {
  final Directory dir = await defaultCatalogDir();
  // repoRoot = the saropa_dart_utils checkout (auto-found by walking up from the catalog dir;
  // add a --repo-root option for installed copies).
  final VerificationReport r = await verifyCatalog(catalogDir: dir, log: stderr.writeln);
  stdout.writeln(r.toJson()['summary']);
}
```

Or delegate wholesale: `exitCode = await runVerifyCatalog(<String>['--catalog-dir', dir.path, ...rest]);`
(exit 1 when a rule that is declared `safe` diverges, so CI can gate on it).

Writes `assets/catalog/verification.json` (ruleId -> `{verified, status, samples, divergences[], patterns[]}`)
and `assets/catalog/VERIFICATION.md`. Neither is read as catalog entries (`loadCatalog` reads every
`*.json`, but this one has no top-level `entries` key, so it contributes nothing).
Standalone: `dart run lib/src/verify/verify_cli.dart [--repo-root <saropa_dart_utils>]`.

Needs: a `dart` on PATH / the running VM, the repo root, and network or pub cache for
third-party packages the util libraries import (`--no-fetch-packages` to stay offline).
Util libraries that import Flutter (`package:flutter`, `material_ui`, `dart:ui`) cannot run on
the plain VM and are reported `unverifiable`.

## 2. Load-time application

Wherever the catalog is loaded for scanning/fixing (after `loadCatalog(dir)`):

```dart
final File f = File(p.join(dir.path, 'verification.json'));
final Map<String, dynamic>? report = loadVerificationReport(f);
final List<CatalogEntry> entries = report == null
    ? loaded                                   // no report: keep declared safety (print a hint)
    : applyVerification(loaded, report, strict: config.strictVerification);
```

Semantics: `safe` + diverged/error/absent-from-report -> `review` (notes say why);
`safe` + verified -> stays `safe`, notes record the sample count; `safe` + unverifiable (flutter,
regex, no template) -> stays `safe` unless `strict`; `review`/`unsafe` are never upgraded.
`applyVerificationDetailed` also returns the downgraded/verified lists for a one-line summary.
A stale report is safe by construction: new `safe` rules missing from it are downgraded until
`catalog --verify` is re-run.

## 3. Existing `fix --verify-equivalence`

`wow/equivalence.dart` (single-finding, per-process) is untouched; the batch verifier is the
catalog-level counterpart and uses the same original-vs-replacement idea with value normalisation
(lists/lazy iterables compare by content, int vs double stays distinct, throws compare by type).
