# 02 - Rule DSL v2 (pattern/rewrite languages survey and design)

## 1. Where we are (read from tool/scanner)
- `token_matcher.dart`: template -> canonical tokens; `$1..$9` = postfix-chain operand (ident/literal/paren + `.x`/`?.x`/`(..)`/`[..]`),
  `$A..$F` = one maximal comma-free argument. Backtracking, repeated hole = whitespace-normalised text equality.
  Boundary check via `_before/_after` token sets plus a `looseTop` flag for `?`/`??` templates.
- `applyTemplate` is plain text substitution: no parenthesisation, no type, no guards, no negative patterns.
- Catalog = flat JSON (`seeds*.json` 283 entries, `generated.json` 994 `reference` entries). `id` is duplicated per alternative pattern
  (string.capitalize appears twice), metadata is copy-pasted per row, and fixtures live in code (`verify/samples.dart` infers hole types).
- Matching is one linear scan per rule per file (O(rules x tokens)); no prefilter beyond the file-level token skip in ARCHITECTURE.md.

## 2. Survey (what to steal / avoid)
| Tool | Strength | Weakness for us |
|---|---|---|
| ast-grep | tree-sitter AST patterns, `$X` single node, `$$$X` multi, `$_` anon; YAML rules with `all/any/not/inside/has`, `constraints`, `transform`, `fix`, `rule tests` (valid/invalid snapshots) | no type info; Dart grammar is community tree-sitter |
| Comby | lang-agnostic `:[x]`, `:[x~regex]`, `:[[x]]` ident, balanced-delimiter aware, `where` clauses (`match`, `rewrite`, `:[x] == :[y]`) | purely syntactic, weak on precedence of rewrites |
| Semgrep | `pattern`, `patterns`(AND), `pattern-either`, `pattern-not`, `pattern-inside/not-inside`, `metavariable-regex/-comparison/-type`, `focus-metavariable`, `fix`, `fix-regex`, ellipsis `...`; test annotations `# ruleid:` / `# ok:` in fixture files; autofix lint `semgrep --test` | `fix` is text substitution (same precedence hazard); types are best-effort |
| OpenRewrite | typed LST, recipes compose (declarative YAML recipes with `recipeList`), preconditions, `RewriteTest` before/after, tags/estimated effort metadata | JVM-heavy; imperative visitors for anything non-trivial |
| Coccinelle | semantic patch: `-`/`+` lines, metavariable *types* (`expression E; identifier f;`), isomorphisms (`!x` ~ `x == NULL`) = equivalence normalisation, `when != E` guards | C-only; its isomorphism table is the key idea (we already normalise `a != null`) |
| Rector (PHP) | rules as classes, set lists = groups/levels, `--dry-run` diff, configured rules | rules are code, not data |
| Dart `fix_data.yaml` | declarative, versioned (`since`), `changes:` (rename, addParameter, replacedBy), `bulkApply`, `element:` URI anchoring, `oneOf` | element-based (rename API), cannot match expression idioms; but its `version`/`bulkApply` fields are worth copying |
| tree-sitter queries | S-expressions, `@capture`, predicates `#eq? #match?`, compiled to a state machine indexed by node kind | needs a tree-sitter Dart grammar; we use analyzer |
| Refaster (Error Prone) | before/after as two *typed methods* (`@BeforeTemplate`/`@AfterTemplate`) => hole types are real Java types; multiple `@BeforeTemplate`s per `@AfterTemplate` = ordered alternatives | needs full type attribution |

Takeaways: (a) typed holes + guards separate from the pattern (Coccinelle/Refaster/Semgrep); (b) fixtures embedded with the rule (Semgrep
annotations, ast-grep tests, OpenRewrite before/after); (c) one `after` with many `before` alternatives (Refaster) fixes our duplicated ids;
(d) isomorphisms as a shared table, not per rule; (e) compile rules into a kind-indexed dispatcher (tree-sitter queries); (f) rewrites must be
precedence-aware, which Comby/Semgrep/ours all lack.

## 3. Evaluation of the current matcher
Good: fast, no resolution needed, whitespace/comment immune, literal-kind aware, cheap to author. Gaps:
1. Operand hole cannot match `a + b`, `!x`, `x ?? y`, casts, `await e`, cascades -> misses (safe) but also cannot express them.
2. No receiver typing: `receiverType` is advisory; `list.length == 0` vs `string.length == 0` collide. Needs optional resolved mode (guard `recv:`).
3. Replacement not re-parenthesised: `a ?? b` bound to `$1` into `$1.isEmpty` yields `a ?? b.isEmpty` (wrong). Boundary heuristics only protect the *outside*.
4. No negative patterns (`x.length == 0` when `x` is nullable-chain `a?.b.length == 0` must NOT become `a.b.isEmpty`; null-aware short-circuit changes semantics).
5. No side-effect/constness guard (`f().substring(0,1)...f().substring(1)` duplicates a call when hole reused).
6. Duplicated ids for alternatives, no inheritance, no since/min-SDK, fixtures not co-located, linear scan per rule.

## 4. Rule DSL v2 (YAML, one file per group, `assets/catalog/rules/<area>/<group>.yaml`)
Pattern syntax: Dart expression/statement text. Holes: `$name` or `$name:Type` (lowercase = single expression of any precedence, parsed as a
real expression node, not a postfix chain; `$$name` = zero-or-more args/elements (variadic, replaces `$A..$F`); `$_` = anonymous).
A repeated hole requires structural equality (same canonical tokens). Back-compat: `$1..$9`/`$A..$F` still lex as legacy holes (migration).
Types: `String`, `String?`, `List`, `Iterable`, `Map`, `num`, `int`, `DateTime`, `Duration`, `Object?`, `E` (element), `Function`. With no resolver a type is checked
*syntactically* where decidable (literal kinds, `.toString()`, known-return chain) and otherwise `unknown`: tier-downgrades the finding to `review` unless
`typeRequired: true` (then skipped).
Keys: `id`, `extends`, `since`, `sdk`, `tier` (safe|review|unsafe), `confidence`, `util`, `import`, `message`, `why`, `docs`, `match` (ordered list,
first alternative that matches wins at a node), `not` (negative patterns tested on the same node), `where`, `fix` (template), `focus`, `tests`, `verify`.
`where` guards (all must hold): `$x: {type: String?}`, `$x: {nullAwareChain: false}`, `$x: {const: true}`, `$x: {pure: true}` (identifier / property chain / literal /
no call except allow-listed getters), `$x: {regex: '^[a-z]+$'}`, `same($a,$b)`, `differ($a,$b)`, `$n: {int: {gte: 0}}`, `inside: loop|async|const-context`,
`sdk: '>=3.0'`, `not-inside: extension on String`. `focus: $x` narrows the reported range (Semgrep focus-metavariable) so the squiggle is on the smallest culprit.
Rendering: `fix` is rendered from a parsed template; each hole insertion consults a precedence table (Dart levels: cascade < assign < `??` < `||` < `&&` <
equality < relational < `+ -` < `* / %` < unary < postfix/primary). If the captured node's level is lower than the slot's required level the renderer wraps in
`( )`, otherwise never (so no redundant parens). The result of the whole fix is wrapped against its *parent* context the same way, retiring `looseTop`.

## 5. Example rules (8)
```yaml
group: string.case            # inherited by every rule in the file
defaults: {since: 1.0.0, sdk: '>=2.19', tier: safe, import: 'package:saropa_dart_utils/string/string_case_extensions.dart'}
rules:
- id: string.capitalize
  tier: review                              # manual form throws on ''
  match: [ "$s[0].toUpperCase() + $s.substring(1)", "$s.substring(0, 1).toUpperCase() + $s.substring(1)" ]
  where: {$s: {type: String, pure: true}}
  fix: "$s.capitalize()"
  why: "Manual form throws RangeError on empty string."
  tests:
    before: ["final t = name[0].toUpperCase() + name.substring(1);"]
    after:  ["final t = name.capitalize();"]
    no_match: ["name[1].toUpperCase() + name.substring(1)", "f()[0].toUpperCase() + f().substring(1)"]  # impure hole
- id: string.isNullOrEmpty
  match: ["$s == null || $s.isEmpty", "$s?.isEmpty ?? true"]
  where: {$s: {type: String?, nullAwareChain: false}}
  fix: "$s.isNullOrEmpty"
  tests: {before: ["if (a == null || a.isEmpty) {}"], after: ["if (a.isNullOrEmpty) {}"], no_match: ["a?.b == null || a?.b.isEmpty"]}
- id: string.containsIgnoreCase
  match: "$a.toLowerCase().contains($b.toLowerCase())"
  where: {$a: {type: String}, $b: {type: String}}
  fix: "$a.containsIgnoreCase($b)"
  tests: {before: ["x.toLowerCase().contains(q.toLowerCase())"], after: ["x.containsIgnoreCase(q)"]}
- id: iterable.isEmpty-via-length
  match: "$l.length == 0"
  not: ["$l?.length == 0"]                  # null-aware: result is bool? semantics differ
  where: {$l: {type: Iterable}}
  fix: "$l.isEmpty"
  tests: {before: ["xs.length == 0"], after: ["xs.isEmpty"], no_match: ["xs?.length == 0", "s.length == 0  // String is also fine but id string.*"]}
- id: iterable.countWhere
  match: "$it.where($$f).length"
  where: {$f: {arity: 1}, $it: {type: Iterable}}
  fix: "$it.countWhere($f)"
  focus: "$it.where($$f).length"
  tests: {before: ["xs.where((e) => e > 1).length"], after: ["xs.countWhere((e) => e > 1)"]}
- id: datetime.isToday
  match: "$d.year == DateTime.now().year && $d.month == DateTime.now().month && $d.day == DateTime.now().day"
  where: {$d: {type: DateTime, pure: true}}
  tier: review                              # utc vs local, DateTime.now() called thrice in original
  fix: "$d.isToday"
  since: 1.2.0
  tests: {before: ["t.year == DateTime.now().year && t.month == DateTime.now().month && t.day == DateTime.now().day"], after: ["t.isToday"]}
- id: object.nullCoalesceEmpty
  match: "$x ?? ''"                         # precedence: `$x` of level < `??` gets parens, e.g. (a ? b : c) ?? ''
  where: {$x: {type: String?}}
  fix: "$x.orEmpty"                         # renderer wraps conditional/cascade/assignment captures automatically
  tests: {before: ["(c ? a : b) ?? ''"], after: ["(c ? a : b).orEmpty"], no_match: ["a ?? 'x'"]}
- id: string.ensurePrefix
  extends: string.case                       # inherits defaults, may override any key
  match: "$s.startsWith($p) ? $s : $p + $s"
  where: {same: [$s, $s], $p: {type: String, pure: true}}
  fix: "$s.ensurePrefix($p)"
  verify: {samples: {$s: ['', 'a', 'ab'], $p: ['', 'a', 'ab']}}   # extra edge values appended to inferred ones
  tests: {before: ["u.startsWith('/') ? u : '/' + u"], after: ["u.ensurePrefix('/')"], no_match: ["u.startsWith('/') ? v : '/' + u"]}
```

## 6. Compilation and speed
1. Parse YAML -> `Rule` IR: each `match` -> pattern AST (analyzer `parseExpression` on holes replaced by sentinel idents `__h_s`), so holes are real nodes and
   precedence/arity is known. Collect `anchor` = (nodeKind, memberName|operator|literalKind) of the pattern root plus its *rarest* required token
   (member name such as `toLowerCase`, `substring`, operator `??`).
2. Build a decision table: `Map<NodeKind, Map<anchorName|*, List<RuleAlt>>>`. One walk of each file's AST visits each node once; at node N look up
   `[kind][name]` and `[kind][*]` and try only those alternatives (typically 0-5 of 1300). Wildcard-rooted rules (`$a + $b`) are bucketed by operator.
3. File prefilter before parsing: one Aho-Corasick automaton over every rule's rarest literal tokens (`.toLowerCase(`, `.substring(`, `??`, `.length ==`);
   a file whose bytes hit no keyword skips parse entirely (cache key already contains catalog hash; automaton is serialised into `.saropa_scan/cache`).
   Rank keywords by corpus IDF so each rule registers its single most selective keyword (rule fires only if its keyword hit).
4. Match = structural unification on analyzer nodes (hole binds subtree; repeated hole compares canonical hash from `lib/src/hash`), then guards in cost order:
   syntactic (const/pure/nullAwareChain) -> regex -> type (resolved mode, lazily: only for nodes surviving all else, memoised per element).
5. Tier arithmetic at runtime: final tier = min(rule tier, worst guard certainty); `unknown` type under `typeRequired:false` downgrades one level and tags `typeUnverified`.
6. Overlap resolution: longest match wins, then `match` order, then higher confidence; losers kept as `related` for the report.
7. Keep the token matcher as a fallback engine (`engine: tokens`) for statement-shaped legacy rules until their migration, behind the same `Rule` interface.

## 7. Migration from seeds*.json
Script `saropa_scan rules migrate --from assets/catalog/seeds.json`: group rows by `id` (merge duplicate ids into `match:` list); `pattern`/`replacement` -> `match`/`fix`
with `$1->$a`, `$A->$$a` (and `$2` etc. renamed by receiver role: `$1` -> `$s`/`$l` from `receiverType`); `receiverType` -> `where: {$recv: {type}}`;
`safety`->`tier`; `message`,`notes`->`message`,`why`; `import`->`defaults.import`; `matcher: reference` rows (generated.json) stay in a separate `generated/` rule set that is
JSON-only and never hand-edited. Pass 1 emits YAML that is semantically identical (legacy holes, `engine: tokens`) and a diff of findings on the repo's own
`example/` + test corpora must be empty; pass 2 upgrades rules one group at a time to typed holes once their fixtures pass. `since` is back-filled from git blame of the util.

## 8. Tooling: `saropa_scan rules ...`
- `rules lint [paths]`: schema validation; every hole used in `fix` is bound in `match`; unused holes; duplicate ids across files; `extends` cycles; `since` <= pubspec version;
  `sdk` constraint parses; `import` file exists and exports the `util` symbol (check against generated catalog); pattern parses as Dart; rule shadowing (alt B subsumed by earlier alt A);
  every rule has >=1 `before` and >=1 `no_match`, and `tier: safe` requires a `verify` (or inferred samples) pass; warns on `$x` of unknown type with `typeRequired` unset.
- `rules test [--rule id] [--update]`: for each `before` -> must yield exactly one finding of that rule, applying the fix must equal the `after` string at the same index
  (post-`dart format` compare), re-scanning `after` must yield zero findings of that rule (idempotence), each `no_match` yields zero findings of that rule; also fuzz: re-parse every
  fixed output (must stay syntactically valid); then call `verify` harness (reuses `verify/samples.dart`, now seeded from `where` types) executing original vs rewritten on sample values.
  `--update` rewrites `after` snapshots (ast-grep style) but prints a diff for review.
- `rules bench`: time per rule and per bucket on a corpus; flags rules that land in wildcard buckets (cost) or whose keyword has hit rate > 5% of files.
- `rules list|explain <id>`: tier, since, which alternatives, why; `rules doc` generates docs/RULES.md and SARIF `rules[]` metadata (helpUri = `docs`).
- CI: `rules lint && rules test` on every PR touching `assets/catalog/rules/**`; `rules coverage` fails if a public util in `lib/` with a catalog entry lost its rule.

## 9. Decisions / open questions
- Use analyzer `parseString` AST (already in pipeline) rather than tree-sitter; resolved mode (`package:analyzer` resolution) is opt-in and only for type guards.
- Ordered alternatives live under one id (fixes duplicate-id rows); per-alternative `tier` override allowed only by splitting into two rules (keeps SARIF ids stable).
- Isomorphisms (`a != null` ~ `null != a`, `!x.isEmpty` ~ `x.isNotEmpty`, parens, `this.`) stay in `normalize/` as one shared table (Coccinelle style), documented and linted.
