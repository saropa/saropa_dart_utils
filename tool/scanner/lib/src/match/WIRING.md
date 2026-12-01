# Matcher wiring notes

No change to `cli.dart`/`scan.dart` is required for the matcher fixes; they are internal.

## Receiver range for the resolved-type layer
`CatalogMatcher.scanSourceDetailed(source, relPath, ...)` returns `List<MatchedFinding>`
(`finding`, `entry`, `captures`, `receiverOffset`, `receiverLength`, `receiverRange`, `receiverType`).
The receiver is hole `$1`; offsets are absolute in the scanned source and are null for regex rules
or patterns without `$1`. `scanSource` is unchanged (returns only the findings).
To wire `--resolve`: in `scan.dart` call `scanSourceDetailed`, and for each item with a non-empty
`entry.receiverType` and non-null offsets call
`TypeVerifier.receiverMatches(file, receiverOffset!, receiverLength!, entry.receiverType)`
(instead of passing the whole finding span) before dropping/downgrading. Keep a
`Map<Finding, MatchedFinding>` (or carry the list) alongside the findings until verification.

## Catalog guards (optional, backwards compatible)
`CatalogEntry.guards` (new field in `catalog/catalog.dart`, omitted from `toJson` when empty):
`noNullAwareInReceiver` (true or hole list, default `$1`), `receiverIsPlainIdentifier`,
`holeIsSideEffectFree` (hole list), `sameTextHoles` (list of holes, or list of lists).
Unknown guard keys are ignored. Details: `guards.dart`. Suggested use for the VALIDATION.md
items: `string.orEmpty` gets `"guards": {"noNullAwareInReceiver": true}`.

## Behaviour changes that rule files may depend on
* Patterns that end in `}` but are expressions (e.g. `$1 ?? {}`) now end exactly at `}`; the
  trailing-boundary check applies (previously they absorbed the following `;`). Statement
  templates (ending `;` or starting with if/for/while/return/...) behave as before.
* A top-level `||` pattern is "loose": it no longer matches directly after or before `&&`.
* A hole wrapped in bare parentheses in a replacement (`($3)`) is not double-wrapped when the
  capture is already fully parenthesised (records `(a, b)` keep their parens).
* An inline/file-suppressed finding still shadows weaker overlapping findings
  (ignoring `datetime.isSameDay` no longer reveals `datetime.isSameDayMonth` on the same span).
