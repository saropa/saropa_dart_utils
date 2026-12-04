# Writing a catalog rule

Rules are JSON entries in `assets/catalog/*.json`. Hand-written rules live in the `seeds*.json` files (`seeds.json`, `seeds_string.json`, `seeds_datetime.json`, `seeds_collections.json`, `seeds_misc.json`, `seeds_dogfood.json`). `generated.json` holds reference entries derived from the library; never edit it by hand, regenerate it with `saropa_scan catalog --refresh`. `verification.json` is produced by `catalog --verify` (see below). Projects can add their own rules through `catalog:` in `saropa_scan.yaml`; a project entry with the same id and pattern replaces the built-in one.

File shape: `{"version": 1, "entries": [ ... ]}` (a bare list also loads). Several entries may share an `id`, one per code shape. Files are loaded in name order; a later entry with the same id and pattern replaces an earlier one.

## Entry fields

| Field | Meaning |
| --- | --- |
| `id` | `area.name`, used in config, suppression comments, baselines and `--rule` |
| `util` | the saropa member that replaces the code |
| `import` | `package:saropa_dart_utils/...` file added by `fix` |
| `matcher` | `tokens`, `regex`, or `reference` (documentation only, never matched) |
| `pattern` | see below; empty for `reference` |
| `replacement` | replacement text with the same holes; omit for report-only rules |
| `receiverType` | expected static type of `$1`, e.g. `String` (used by `--resolve` and by verification) |
| `confidence` | 0-1 likelihood the match is a true duplicate (for `needsResolve` rules: while the type is unproven) |
| `needsResolve`, `resolvedConfidence` | see "Type-ambiguous rules" below |
| `safety` | `safe`, `review`, `unsafe` |
| `message`, `notes` | user-facing headline; caveats |
| `why` | **required** for every matchable id: why the replacement is worth making (see below) |
| `guards` | optional extra conditions on the match, see below |

## Template syntax (`tokens`)

`pattern` is Dart source, parsed as an expression (or as a statement when it ends in `;` or starts with a statement keyword). Matching works on a canonical token stream: spacing, comments and the names of local variables do not matter. Holes:

- `$1` ... `$9`: operand expressions. The same hole repeated must match the same code each time.
- `$A` ... `$F`: argument holes (for example a lambda parameter or a call argument).

```json
{"id": "string.capitalize", "matcher": "tokens",
 "pattern": "$1[0].toUpperCase() + $1.substring(1)",
 "replacement": "$1.capitalize()", "receiverType": "String",
 "confidence": 0.9, "safety": "review",
 "import": "package:saropa_dart_utils/string/string_case_extensions.dart",
 "message": "Consider string.capitalize() ...",
 "why": "The manual form throws a RangeError on an empty string; capitalize() returns it unchanged."}
```

## The `why` field (required)

Every finding states its reason. The message shown in VS Code Problems, CLI text, SARIF and markdown reads:

```text
<message> Why: <why> Replace with `<new code>`.
```

Write `why` once per rule id, on one entry in one seed file; every other entry of that id, in any file (including `catalog:` overlays), inherits it at load time. Two different `why` texts for one id fail `test/catalog/shipped_why_test.dart`, as does a matchable id without one. `catalog --refresh` keeps any `why` already in `generated.json`, and `catalog --verify` never changes it. It also appears in `explain`, the Finding JSON (`why`) and the SARIF rule `fullDescription`/`help`.

A good reason:

- is one or two full sentences ending with a period, in plain language;
- names a concrete benefit or the bug the util avoids: a crash on empty input, a wrong result across a DST change, an off-by-one, a double evaluation, an allocation;
- is true to what the util actually does (read its source and tests; do not promise null safety, Unicode handling or performance the util does not provide);
- holds for every pattern of the id, since all of them share it;
- keeps backticks balanced (report truncation shortens text between backticks).

Not a reason on its own: "more readable", "cleaner", "simpler", "best practice", "use the util". A readability benefit counts only when it is specific, for example "states the intent in one call where the ternary must be read twice to spot the swapped branches".

Library-copy findings (`lib.*` rules from `libmatch`) have no catalog entry; their reason comes from the match tier (exact, literal, near). Candidate rules written by `libmatch --derive-catalog` carry a generic `why` that the reviewer should sharpen before adding the rule.

Matches are non-overlapping, must start and end at a sensible boundary (a match is not cut out of the middle of a larger operator chain) and must have balanced brackets. Patterns whose top operator binds loosely (`?:`, `??`, `||`) are never cut out of a `&&` chain.

For `regex`, `pattern` is a Dart RegExp source matched against the source text; use it only when the token form cannot express the idea. Regexes that are too long, have nested quantifiers or do not compile are rejected at load time. Regex rules cannot be verified (no template) and are therefore never proven `safe`.

## Guards

`guards` is an object; every key is optional, unknown keys are ignored, and a match is kept only if all guards pass. Hole names are written `"$1"`.

| Guard | Value | Rejects the match when |
| --- | --- | --- |
| `noNullAwareInReceiver` | `true` (hole `$1`) or a list of holes | the hole's text contains `?.`, `?[` or `?..` (the replacement would not be null-aware) |
| `receiverIsPlainIdentifier` | `true` (hole `$1`) or a list of holes | the hole is not a single identifier (`a.b`, `f()` and `x[0]` are rejected) |
| `holeIsSideEffectFree` | list of holes | the hole contains a call, `++`/`--`, an assignment, `await` or a cascade (the pattern repeats the hole, so evaluating it twice would change behaviour) |
| `sameTextHoles` | `[["$1","$2"]]` or `["$1","$2"]` | the listed holes are not textually equal (ignoring whitespace) |
| `matchInStrings` | `true` / `false` | (regex rules only) forces or forbids matching inside string literals; by default a regex that contains a quote, `#` or an escaped `[` may match inside strings |

Example: `{"id": "string.orEmpty", "pattern": "$1 ?? ''", ..., "guards": {"noNullAwareInReceiver": true}}` does not flag `a?.name ?? ''`.

## Safety tiers

- `safe`: behaviour-identical to the original for all inputs of `receiverType`. Applied by default `fix`.
- `review`: equivalent in normal use but differs on edge cases (empty string, null, exceptions); applied only with `--safety review`.
- `unsafe`: report only, never applied.

When in doubt choose the lower tier and state the difference in `notes`. Confidence below about 0.6 should be report-only (omit `replacement`); findings under 0.5 are hidden from default reports.

Declaring a rule `safe` is a claim that must be proven. The loader applies the verification policy to every `safe` entry using `verification.json`: it stays `safe` only when the report says `verified` (or `verified-extracted`, checked against the extracted member source); `diverged`, `error`, `unverifiable` and "not in the report" all become `review` with a note ("safe not proven: ..."). This is the default (strict) policy; `--lenient-verification` (config `strictVerification: false`) keeps unverifiable rules `safe`. A rule is never upgraded by verification. Typical reasons a `safe` rule cannot be proven: a regex matcher, no sampler for the receiver type, or a util library that needs Flutter and cannot run on the plain Dart VM. Declare those `review` honestly.

## Verification

`saropa_scan catalog --verify --allow-exec` (from the library checkout, or with `--repo-root`) synthesises typed inputs for each hole (edge cases such as empty, whitespace, null, negative, unicode), runs the original expression and the replacement side by side in a generated Dart program, and records `verified`, `diverged` (with example inputs), `error` or `unverifiable` per pattern in `verification.json`; `assets/catalog/VERIFICATION.md` is the readable table. This executes generated code in a scrubbed child process with a timeout, but with no network or filesystem isolation, so run it only on a checkout you trust. For one rule or an ad-hoc pair use `verify-equivalence --allow-exec --rule <id>` or `--original <expr> --replacement <expr> --type String --param s`.

After changing `verification.json`, `libindex.json` or any rule, re-embed the catalog (`saropa_scan catalog --embed`, or `dart run tool/gen_embed.dart`) so compiled executables see the same rules; a test (`test/cli_core/catalog_embed_test.dart`) compares the embedded copy with `assets/catalog`.

## Fixtures and tests

1. Add a fixture to the area's rule test: `test/catalog/string_rules_test.dart`, `datetime_rules_test.dart`, `collections_rules_test.dart` or `misc_rules_test.dart`. Each rule pattern needs exactly one case: `_Case(id, pattern, pos, expected, neg)` where `pos` must produce a finding whose fix text is exactly `expected`, and `neg` is a near-miss that must not trigger that entry. The tests also check metadata (matcher, tier, confidence range, non-empty message, import path) and that the util and import exist in `lib/`.
2. For precision problems add a case to `test/catalog/precision_regression_test.dart`; for matcher behaviour use `test/catalog_match_test.dart`.
3. Run `dart test test/catalog` in `tool/scanner` (the default `dart test` is the fast suite; `dart test -P all -j 1` runs everything, see `test/README.md`). `test/catalog/dogfood_rules_test.dart` holds real-snippet false-positive regressions that must stay under confidence 0.5.
4. Dry run against a real project: `saropa_scan fix <project> --dry-run --rule <id>`; read every hunk, then analyze and test the result.
5. Use `saropa_scan why-not <id> <file>:<line>` to see where a pattern stops matching and `explain <id>` to print the rule as loaded (including a downgraded tier and its notes).
6. After library changes run `saropa_scan catalog --refresh` and review the generated diff.

## Type-ambiguous rules: `needsResolve`

Some patterns fit several receiver types (`x.isNotEmpty ? x : null` is valid for String, List, Map, Set). Mark such a rule:

```json
{ "id": "list.nullIfEmpty", "receiverType": "Iterable", "needsResolve": true,
  "confidence": 0.35, "resolvedConfidence": 0.65, ... }
```

* `receiverType` names the type the util is defined on. The receiver is the `$1` hole (or the first operand).
* `confidence` is what the finding gets while the type is unproven. Keep it below the display tier (0.5): unproven findings are hidden by default (`--all` shows them) and the footer says "N type-ambiguous findings hidden".
* `resolvedConfidence` is the confidence once the receiver type is CONFIRMED (default: confidence + 0.05).
* After a scan, every `needsResolve` finding is checked automatically (`--no-resolve` turns it off; `--resolve` checks every typed rule):
  confirmed raises the confidence to `resolvedConfidence`; provably another type drops the finding; unresolved keeps the low confidence and demotes a `safe` fix to `review`.
* When two rules overlap on the same span and the winner (higher confidence) fails the type check, the rules it beat are retried, so a String rule that wins over a List rule does not lose the List finding. Give both rules a `receiverType`.
* Resolution needs no `dart pub get`: without a package config the core types (String, List, Map, Set, num, DateTime, Iterable) resolve through an in-memory config and package types come back unknown. Without any Dart SDK (an AOT executable on a machine with no `dart`/Flutter on PATH, no `DART_SDK`) a syntactic fallback proves the type from literals, `.toString()`/`.toList()`, `as T` casts and explicitly declared types of locals, parameters and fields; everything else stays unresolved. See `plans/scanner/research/19_resolve_without_sdk.md`.
* Write fixtures for both receivers (the right type and a near-miss type) so the rule is covered either way.
