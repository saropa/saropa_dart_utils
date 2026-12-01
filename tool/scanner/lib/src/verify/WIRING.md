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
third-party packages the util libraries import (opt-in with `--fetch-packages`; default is offline).
Util libraries that import Flutter (`package:flutter`, `material_ui`, `dart:ui`) cannot run on
the plain VM: when the member under test is pure they are verified from a member-pruned copy and
reported `verified-extracted` (see 2b); otherwise `unverifiable`. Hole types are inferred from the real
signature of the replacement member (`signatures.dart`, analyzer parser only), so no Flutter SDK is needed.
Results where every sample yields the same value, or every sample is non-deterministic, are reported
`unverifiable` (inconclusive) rather than `verified`.

## 2. Load-time application (POLICY: strict by default)

Owner decision: a `safe` rule is only kept `safe` when verification PROVED it (`verified` or
`verified-extracted`). Unverified (`unverifiable`), `error` and missing-from-report `safe` rules are
downgraded to `review` with the note `safe not proven: <reason>`; `diverged` is always `review`.
Opting out is explicit: config `strictVerification: false` or CLI `--lenient-verification`
(then merely `unverifiable` rules keep `safe`; error/absent/diverged still downgrade).

```dart
final File f = File(p.join(dir.path, 'verification.json'));
final Map<String, dynamic>? report = loadVerificationReport(f);
final AppliedVerification? applied = report == null ? null : applyVerificationDetailed(loaded, report, strict: config.strictVerification);
final List<CatalogEntry> entries = applied?.entries ?? loaded;   // no report: declared safety kept (print a hint)
// footer for `catalog --list` / doctor:
//   applied.safeProven, applied.safeUnprovenDowngraded, applied.safeUnprovenKept, applied.summaryLine
//   e.g. "198 safe rule(s) proven; 31 safe rule(s) downgraded to review (unverified)"
```

`strict` DEFAULTS TO `true` in `applyVerification` / `applyVerificationDetailed`, so existing call sites
(`cli.dart:258`, `cli.dart:580`) are already strict; they only need to pass the opt-out.

### Exact wiring lines for cli.dart / config.dart

* `config.dart`: add `final bool strictVerification;` (default `true`) parsed from YAML key
  `strictVerification` (bool; non-bool is a config error). Include it in the config's JSON/`toString`.
* `cli.dart` (`catalog`, `scan`, `fix`): add flag `--lenient-verification` (negatable: false, default off);
  effective `strict = !results.flag('lenient-verification') && config.strictVerification`
  (the CLI flag wins over the config only toward lenient).
* Replace `applyVerificationDetailed(entries, report)` at both sites by
  `applyVerificationDetailed(entries, report, strict: strict)` and print `r.summaryLine`
  (or `'${r.safeUnprovenDowngraded} safe rules downgraded (unverified)'` when > 0) in the footer.
* `verify_cli.dart` is unchanged (it reports; the policy is applied at load time).
* Pure policy function (unit-tested): `safeDowngradeReason(status:, reason:, verifiable:, strict:)` in
  `apply_verification.dart` returns null to keep `safe`, else the downgrade reason.

Semantics: `safe` + verified / verified-extracted -> stays `safe` (notes record the sample count);
`safe` + diverged/error/absent -> `review`; `safe` + unverifiable -> `review` unless lenient;
`review`/`unsafe` are never upgraded. A stale report is safe by construction: new `safe` rules
missing from it are downgraded until `catalog --verify` is re-run.

## 2b. What `verified-extracted` means

Util files that import Flutter (`material_ui`, `flutter`, `dart:ui`) cannot run on the plain VM. When the
member under test is itself pure, `extract.dart` builds a copy of the util file in which only
Flutter-bound imports are dropped (or redirected to their own pruned sibling copy) and members the
compiler rejects are blanked out. The member under test (and the helpers it needs) keep their real source
text; if the member itself does not compile without Flutter the rule stays `unverifiable`. Results are
labelled `verified-extracted`, never `verified`. `part` files are inlined into the copy.

## 3. Existing `fix --verify-equivalence`

`wow/equivalence.dart` (single-finding, per-process) is untouched; the batch verifier is the
catalog-level counterpart and uses the same original-vs-replacement idea with value normalisation
(lists/lazy iterables compare by content, int vs double stays distinct, throws compare by type).
