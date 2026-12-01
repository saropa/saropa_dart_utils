# Known scanner issues found by the e2e suite

Affected tests are marked `skip` with a reason.

## 1. (FIXED) Rules ignore receiver types: custom classes get textual matches

Fixed: the default scan type-checks `needsResolve` rules (verification no longer drops the flag); the e2e test now runs unskipped on the default scan. `--no-resolve` still reports unverified candidates.

`list.lastOrNull` (and likely every `receiverType` rule) matches on tokens only.
Repro (`demo/lib/core/containers.dart`):

```dart
class Stack { bool get isNotEmpty => ...; String get last => ...; }
String? peek(Stack stack) => stack.isNotEmpty ? stack.last : null;
```

`saropa_scan scan demo` reports `list.lastOrNull` at `containers.dart:18` with a
`safe` fix, and `fix` rewrites it to `stack.lastOrNull`, which does not compile.
Test: `scan golden > custom class with its own isNotEmpty/last ...` (skipped).
Until fixed, e2e copies of the demo omit that file (`copyDemo`).

## 2. Minor / observations (not skipped)

* `fix` has no `--low-priority` option (only `scan` does); it follows the config.
* `dupes` suggests the generic name `sharedRender` (the reported range no longer
  includes the doc comment).
* `dupes` also reports one small expression-level cluster in the demo (the
  day-comparison expression copied into `local_helpers.dart`); the e2e dupes
  test asserts exactly that.
* A scanner `fix` writes `// saropa_scan: <rule> (was: ...)` provenance comments
  by default (`--comment brief`); a test asserts they never cause rescan findings.
* `fix`'s "Applied N fix(es)" count and `dupes` exit code 1 when clusters exist
  are asserted as current behaviour.

## 2. `list.nullIfEmpty` on `xs.isNotEmpty ? xs : null` (List receiver) is not reported

The pattern also fits `string.nullIfEmpty`; the matcher keeps one finding per range (the String rule),
and the default type check (`needsResolve` rules) correctly drops it because the receiver is a `List`.
The List finding that would be right was already discarded by overlap resolution. Fix belongs in the matcher
(keep overlapping candidates of ambiguous rules until the type check ran).
