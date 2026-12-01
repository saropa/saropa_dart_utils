# Metrics: saropa_lints is the source of complexity findings

Status 2026-12-01: supersedes the earlier "native engine, option (b)" decision. Scope cut approved in
`INTEGRATION_AND_OVERLAP.md` section 5. Reference (read-only): `saropa_lints`
(`lib/src/rules/code_quality/complexity_rules.dart`, `architecture/structure_rules.dart`) and its
`VIOLATION_EXPORT_API.md`.

## Decision

- The scanner produces **no complexity findings**: no `metrics.*` ruleIds, no `metric:*` kinds, no `metrics:` key in
  `saropa_scan.yaml`, no thresholds, no `kSaropaLintsRuleFor`. Every function would otherwise appear twice in Problems
  (same numbers, same verdicts) for zero new information.
- saropa_lints already provides the rules: `avoid_high_cyclomatic_complexity` (> 15), `avoid_deep_nesting` (> 5),
  `avoid_long_functions` (> 100 code lines), `avoid_long_parameter_list` (> 5), `avoid_god_class` (> 15 fields or
  > 20 methods), plus the complex-condition and file-length families. Cognitive complexity, return count, Halstead
  and build size are not offered by either tool and are dropped.
- Kept, internal only: `tool/scanner/lib/src/metrics/` reduced to `function_metrics.dart`, `metrics_collector.dart`
  and `metrics_index.dart` (cyclomatic + code lines per function, about 600 lines instead of 1445). It exists because
  lints' export never carries a metric value (only violations over a threshold) and nothing there answers "how
  complex is this duplicated block". Wiring: `CloneRunner.run(complexityWeight: true)` multiplies each cluster ROI
  score by the mean member weight `1 + log2(cyclomatic)`; the flag is documented in
  `tool/scanner/lib/src/metrics/WIRING.md`. The cyclomatic definition is pinned to the lints counter (closures not
  descended, flat switch 0.2 per case, `??` counts), so ranking and the lint verdict agree.

## saropa_lints violation export, current schema (1.0)

File `reports/.saropa_lints/violations.json`; also the extension export `getViolationsData()`. Root: `schema`
(`"1.0"`), `version`, `timestamp` (ISO UTC), `sessionId`, `config` (`tier`, enabled rules, ...), `summary`
(`filesAnalyzed`, `filesWithIssues`, `totalViolations`, `bySeverity`, `byImpact`, `issuesByFile`, `issuesByRule`,
`ruleSeverities`), `violations[]`. Each violation:

| Field | Type | Notes |
| --- | --- | --- |
| `file` | string | workspace-relative, forward slashes |
| `line` | int | 1-based; `column`, `endLine`, `endColumn` planned for 1.1 (line only today) |
| `rule` | string | e.g. `avoid_high_cyclomatic_complexity` |
| `message` | string | prefixed `[rule]` |
| `correction` | string? | absent when the rule has none |
| `severity` | `error` / `warning` / `info` | analyzer severity, IDE axis |
| `impact` | `critical` / `high` / `medium` / `low` / `opinionated` | business-priority axis |
| `priority` | number | FIX PRIORITY score (import graph + layer + impact); array is sorted by it, descending |
| `owasp` | `{mobile: string[], web: string[]}` | lowercase ids, empty arrays for non-security rules |

Consumers must ignore unknown fields (minor versions add optional fields). The earlier note that the export only has
`file,line,rule,message,severity,impact` is stale.

## How the scanner uses it (planned, INTEGRATION_AND_OVERLAP.md I3, not built)

1. Read `getViolationsData()` from `saropa.saropa-lints` exports, falling back to the JSON file; check `timestamp`
   freshness and show "stale" instead of trusting old data.
2. Join on `file` + `line` inside a clone member range (no ranges in the export yet).
3. Clone ranking later becomes `score * weight * (1 + log(1 + sum(priority)))` over the members' violations, and the
   report can say "also N lint hits", with `impact`/`owasp` shown as-is (never re-scored here).
4. Never a hard dependency: without lints the complexity weight alone ranks clusters.
5. Dedupe in Problems: do not publish a scanner finding on a line where lints reports a rule mapped in
   `kRuleRemediations`; offer it as a code action on the lint instead (I4).

## Open points

- Ask saropa_lints for `endLine`/`column` (already planned as 1.1) so the join is range based.
- If lints ever exposes thresholds in config, nothing changes here: we do not report thresholds.
