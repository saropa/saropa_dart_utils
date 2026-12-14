# BUG-048: scanner: findings cannot be suppressed with the standard `// ignore:` comment

**File:** `tool/scanner/` (suppression handling; README "Suppress a finding" section, line ~165)
**Severity:** 🟡 Medium
**Category:** Missing Feature / Logic Error
**Status:** Fixed

---

## Summary

`saropa_scan` findings appear in the editor Problems panel next to Dart analyzer and `saropa_lints` diagnostics. Those use `// ignore: <rule>` and `// ignore_for_file: <rule>`. The scanner accepts only its own `// saropa_scan:ignore <ruleId>`. A developer who uses the standard comment on a scanner finding gets no effect and no message. The scanner must honor `// ignore: <ruleId>` (and `// ignore_for_file: <ruleId>`) for its own rule ids.

---

## Attribution Evidence

The emitter is the scanner in this repo.

```bash
grep -rn "saropa_scan:ignore" tool/scanner/README.md
# 165: Suppress a finding with `// saropa_scan:ignore <ruleId>[, <ruleId>]` on the same or the previous line ...
grep -rn "string.isContainsAnyInList" tool/scanner/assets/catalog/seeds_string.json
# 575: "id": "string.isContainsAnyInList",
```

Problems-panel entry: `owner: saropa_scan`, `code: string.isContainsAnyInList`.

---

## Reproducer

```dart
// ignore: string.isContainsAnyInList -- exact membership on a Set
bool f(List<String> parts, Set<String> words) =>
    parts.any((String w) => words.contains(w)); // LINT: still reported (should be suppressed)

// saropa_scan:ignore string.isContainsAnyInList
bool g(List<String> parts, Set<String> words) =>
    parts.any((String w) => words.contains(w)); // OK: suppressed today
```

---

## Expected vs Actual

| | Behavior |
|---|---|
| **Expected** | `// ignore: <scannerRuleId>` on the same line or the line above suppresses the finding. `// ignore_for_file: <scannerRuleId>` suppresses it for the file. A `-- reason` suffix is allowed, as for analyzer ignores. |
| **Actual** | Only `// saropa_scan:ignore` and `// saropa_scan:ignore-file` work. `// ignore:` is silently ignored. |

---

## Root Cause

The suppression parser recognizes only the `saropa_scan:` comment prefix. It does not read the standard ignore syntax that every other diagnostic in the same Problems panel uses.

---

## Impact

- Developers use the standard comment by habit (and repo rules require `// ignore:` with a reason) and the finding stays.
- Editor quick-fix "ignore this diagnostic" produces `// ignore:` comments that have no effect on scanner findings.
- Two ignore syntaxes in one file for one panel is a source of silent failures.

---

## Suggested Fix

- Parse `// ignore: a, b -- reason` and `// ignore_for_file: a, b` alongside the existing syntax. Match scanner rule ids (`string.isContainsAnyInList`) exactly. Ignore ids that belong to other tools.
- Keep `// saropa_scan:ignore` working.
- Update the README "Suppress a finding" section and the "A finding is wrong" troubleshooting line.

---

## Expected Results (test both)

Must be suppressed:

```dart
// ignore: string.isContainsAnyInList
bool a(List<String> l, Set<String> s) => l.any((String e) => s.contains(e));

bool b(List<String> l, Set<String> s) => l.any((String e) => s.contains(e)); // ignore: string.isContainsAnyInList -- reason
```

Must still be reported:

```dart
// ignore: some_other_rule
bool c(List<String> l, String s) => l.any((String e) => s.contains(e));
```

---

## Missing Tests

No test covers `// ignore:` handling. Add cases for the previous-line form, the trailing form, `-- reason`, `ignore_for_file`, and an unrelated rule id.

---

## Environment

- saropa_dart_utils scanner: current `main`
- Related: BUG-047 (the finding that exposed this)

---

## Finish Report (2026-12-14)

Defect: scanner findings ignored the standard `// ignore:` and `// ignore_for_file:` comments, so editor quick-fixes had no effect.

Change: `tool/scanner/lib/src/match/suppress.dart` parses both forms alongside `saropa_scan:ignore`.
- Ids are comma-separated; a `-- reason` suffix is cut; prose after the last id is dropped.
- `*` and an empty list suppress nothing.
- A trailing `// ignore:` covers only its own line; a standalone one covers its line and the next.
- `Suppressions.parse` (used only by the pipeline's library-silenced fallback) is line-based and does not tokenize comments, so a directive inside a string literal there is read as a directive. This matches the pre-existing `saropa_scan:ignore` behavior and is not addressed.

Tests: `test/robustness/matcher_edge_test.dart` covers previous-line, trailing, reason suffix, `ignore_for_file`, other rule, bare, `*`, prose and no-leak cases. Run: matcher_edge, match, explain and commands_diag test paths; 121 passed, 1 skipped (pre-existing).
