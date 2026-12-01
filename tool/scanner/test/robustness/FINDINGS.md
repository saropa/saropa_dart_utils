# saropa_scan robustness findings

Tests: `test/robustness/{matcher_edge,scan_fs,normalizer_property}_test.dart` (+ `helpers.dart`).
Default run: all green (known bugs are `skip: bug(...)`). Reproduce every bug with
`ROB_BUGS=1 dart test test/robustness` (the base64 case blocks for minutes; use `--plain-name` to select).
Fuzz seeds are fixed (`0xC0FFEE + n`, LCG seeds 1234 / 99). Run as root: chmod-based tests auto-skip.

## Ranked bugs

### 1. HIGH - safe-tier `datetime.isWeekend` changes semantics (no precedence guard for `||` patterns)
Repro: `p && d.weekday == DateTime.saturday || d.weekday == DateTime.sunday` => `p && d.isWeekend` (original is `(p && sat) || sun`).
Also `sat || sun && p` => `d.isWeekend && p` (original `sat || (sun && p)`). Fix is tier `safe`, so `fix --safety safe` applies it silently.
Cause: `match/token_matcher.dart` precedence guard handles tighter operators before the match, but an `||`/`&&`-rooted pattern matched in the middle of a looser/tighter `&&`/`||` chain is not rejected.
Tests: matcher_edge "safe-tier fixes must preserve semantics".

### 2. HIGH - redundant-paren stripping gives unbalanced match ranges => invalid fix text
Repro: `(a) ?? ''` => range `a) ?? ''`, replacement leaves `(a.orEmpty()`. Same for `s[0].toUpperCase() + (s.substring(1))`,
`(s[0].toUpperCase()) + s.substring(1)`, `(s)[0]...`, `(x) < 0 ? 0 : (x)`.
Cause: `normalize/normalize.dart` drops redundant `(`/`)` tokens, so a token span maps to a source slice that cuts through a paren pair; `matcher._make` uses first/last token offsets.
Mitigation present: FixRunner re-parses and rolls back (see #6), so it surfaces as lost fixes, not corrupt files; but `scan --format json` still proposes broken `newText` (IDE/other consumers).
Tests: matcher_edge "redundantly parenthesised receiver", scan_fs "proposed fix text keeps code valid".

### 3. HIGH - dangling else: `if (v != null) o.add(v); else o.clear();` => `o.addNotNull(v); else o.clear();`
Statement pattern for `list.addNotNull` matches an `if` that has an `else`. Invalid code (rolled back by FixRunner). Cause: pattern end not anchored against a following `else`.
Test: matcher_edge "if-not-null add with else branch".

### 4. HIGH - one StackOverflowError / analyzer error aborts the entire scan
`scan.dart::_processFile` only catches FileSystemException and FormatException. A file with a ~10k..60k-term binary chain
(`a + a + ... `, generated tables, long concatenations) overflows the stack in normalize/analyzer visitors and the exception propagates out of `runScan`
(and kills the worker isolate in `runScanAsync` => "scan worker failed"). Analyzer-internal parser assertions (seen with token-soup input under asserts) are the same class.
Fix: catch `Object` per file, record in `errors`, continue; consider an iterative visitor or size guard.
Tests: scan_fs "deep binary chain", matcher_edge "deep binary-expression chain".

### 5. MEDIUM - regex rule is quadratic on long identifier-char runs (ReDoS-like)
`string.getEverythingAfter` pattern `(\w+)\.substring\s*\(\s*\1\.indexOf...` (also run via `mayMatch` pre-filter). A file with an embedded base64 blob:
10k chars 0.2s, 40k 3.4s, 80k 11s, 300k+ minutes (hangs scan; sync loop cannot be cancelled by `CancelToken`/timeouts).
Fix: anchor with `\b` + possessive-style guard, or require a leading non-word lookbehind `(?<!\w)`; run regex rules on a comment/string-stripped copy.
Test: scan_fs "long unbroken identifier-char run".

### 6. MEDIUM - FixRunner rolls back every fix in a file when a single fix breaks parsing
Repro: file with `(a) ?? ''` finding plus a valid `capitalize` finding: result "failed to parse; rolled back" for both; 0 applied.
Cause: validation is per file, not per edit group. Test: scan_fs "one invalid fix must not roll back the other valid fixes".

### 7. MEDIUM - `await a ?? ''` => `await a.orEmpty()` ; `a?..add(1) ?? []` => invalid
Receiver holes bind to the operand text without checking `await`/cascade (`..`, `?..`) context. `await` case parses (so FixRunner applies it at review tier) but changes meaning/type.
Tests: matcher_edge "await receiver", "cascade receiver".

### 8. MEDIUM - O(n^2) overlap/dup filtering in `CatalogMatcher.scanSource`
`kept.any(...)` per candidate: 5k hits 4.7s, 10k hits 17s, 20k hits 62s in one file (generated code with many hits).
Test: matcher_edge "huge single line".

### 9. LOW
- Regex-matcher rules fire inside string literals and `/* */` bodies; `_inComment` is a same-line `//` prefix test, so `var a = 'http:// x'; b.isNullOrEmpty` is a false NEGATIVE and a multi-line block comment middle line is a false POSITIVE. (matcher.dart `_inComment`)
- Suppression parsing is a per-line regex: a `// saropa_scan:ignore <rule>` inside a string literal suppresses; `///` doc lines also match (`//` prefix of `///`). (match/suppress.dart)
- Lone `\r` (CR-only) files: analyzer `LineInfo` does not split on CR so findings report line 1 with huge columns (FixRunner does treat CR as a break => mismatch).
- Syntax-error files are scanned best-effort and silently (no entry in `errors`; `NormalizedUnit.hasErrors` unused).
- Symlinked `.dart` files are skipped silently (`listSync(followLinks:false)` yields `Link`).
- Generated files (`// GENERATED CODE - DO NOT MODIFY BY HAND`, only `*.g.dart`/freezed/mocks by name are excluded) are scanned and fixes proposed.
- Baseline fingerprint `rule|file|exactHash` (literals/strings abstracted, locals not renamed): baselining one occurrence suppresses any later identical-shape occurrence in the same file.
- Safe-tier rules with repeated holes (`$1` twice) match call receivers (`g().isNotEmpty ? g().last : null` => `g().lastOrNull`): changes number of calls.
- `exactHash(tokens, 0, to > length)` throws RangeError; `winnow(k<=0 || w<=0)` throws/loops (callers must clamp).
- String interpolation `'v $a'` vs `'v $b'` hash equal (STRI abstraction).
- `'a' 'b' ?? ''` (adjacent strings) => `'a' 'b'.orEmpty()`.

## Verified OK (no bug found)
Empty/whitespace/BOM-only files; non-UTF8 and UTF-16 files (error reported, others scanned); symlink loops; dangling symlinks; dir named `x.dart`;
2MB word-separated single-line file; 50k-line file; 2000-deep paren/list/call nesting; Dart 3 syntax (records, patterns, sealed, extension types, enhanced enums);
part/part-of; string/line/doc/nested-block comments and raw/triple/interpolated strings do not match token rules; CRLF/LF/mixed fix round-trips are byte faithful and idempotent;
BOM files fix correctly through runScan (File decode strips BOM); stale/deleted/non-UTF8 files at fix time are skipped; findings and JSON are byte-identical across runs,
`runScanAsync` jobs=1/2/4/8, cache on/off, and file-creation order; glob forms (`dir`, `dir/`, `dir/**`, `./dir/**`, backslashes, `**/x/**`) agree; `.gitignore` CRLF/negation;
normaliser invariance under rename/reformat/comments/trailing commas/redundant parens (1000 generated programs); mutations always change the hash; no collisions among 5000 distinct programs.
Not testable here: unreadable/read-only files (tests auto-skip when running as root).

## Status after the bug sweep
Fixed (tests in `test/bugsweep/`): #6 (FixRunner already rolls back per fix; test added), string interpolation hash collision
(`CanonToken.hashText`, exact hash only), `exactHash`/`winnow` clamping. Still open, see `plans/scanner/BUGSWEEP_HANDOFF.md`:
baseline dedupe (helper `occurrenceFingerprints` ready, wiring in scan.dart/pipeline.dart), repeated holes with calls in safe tier.
