# Wiring the 1-for-1 assurance ladder (for owners of cli.dart / fix / clones / libmatch)

Code: `lib/src/assure/` (import `package:saropa_scan/src/assure/assure.dart`). Nothing outside it was edited.
Design: `plans/scanner/dupes/04_one_for_one.md`; notes: `plans/scanner/research/assure_notes.md`.

## API
```dart
final Assurance a = await assess(AssureRequest(
  source: fileText, start: off0, end: off1,       // original snippet in the file
  replacement: 'isBlank(name)',                   // call text
  utilSource: 'bool isBlank(String s) => s.trim().isEmpty;', // body/signature (libmatch/catalog/cluster extractor)
  filePath: abs, projectRoot: root, importUri: 'package:saropa_dart_utils/string/...dart',
  allowExec: opts.allowExec,                      // L4, never runs without it
  runProjectTests: opts.allowTests,               // L5, opt-in (temp COPY of the project)
  freeVarTypes: {...},                            // L4 probes (name -> Dart type)
));
applyAssuranceToFinding(findingJson, a);          // sets fix.safety (never upgrades) + adds fix.assurance
```
`fix.assurance = {label, layers:[{layer,status,ran,cap,reason,details}], hazards:[{id,severity,message,layer}], paramNotes?}`.
Mapping: PROVEN/VERIFIED -> safe, TESTED/REVIEW -> review, UNSAFE -> unsafe (so `fix_runner` and
`apply_verification` keep working; only additive JSON keys).

## Call sites
1. `libmatch/` findings: call `assess` per finding after the replacement text is built; pass the util's source slice.
2. Catalog rules: same, `utilSource` from the catalog entry/`verify/extract.dart`; labels sit beside the existing `verified` status.
3. `clones/` cluster extraction: `assess` per occurrence (cluster label = min over occurrences; apply only the proven subset);
   call `optimizeParams(columns, statementsSaved:, riskReview:)` (pure, `param_opt.dart`) on the occurrence x hole matrix before
   generating the util; honour `ParamPlan.rejected`.
4. CLI: add `--allow-exec` (already used by verify) and `--allow-tests` and pass them through; `fix` should auto-apply only
   `fix.safety == 'safe'` (PROVEN/VERIFIED), TESTED only with a new `--allow-tested`.

## Rules (tested)
* label = MIN over layers that ran; skipped/unavailable layers only cap (L1/L2 skipped -> REVIEW max; L4/L5 skipped add nothing).
* L4 and L5 never run unless their flag is set (even an injected runner is not called).
* PROVEN needs L1 token-identical, L2 clean, zero hazards (notes included). `unknown` hazards cap TESTED.
