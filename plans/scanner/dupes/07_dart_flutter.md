# 07 - Dart/Flutter-specific duplication and choice of extraction target

Scope: WS-B (`tool/scanner/lib/src/clones/`). Today `UtilSuggestion` only knows "top-level function" or
"extension form" (`extensionForm`). This note adds a pattern catalogue, a target-selection rule, a
universality score and a contribution recipe. All of it can be implemented as a post-pass over `CloneCluster`
(it needs the anti-unifier's `CloneParameter` list plus a light syntactic profile of the cluster's first block).

## 1. Pattern catalogue

"AST shape" is detectable with `parseString` (no resolution); "needs types" means resolved mode is optional but improves precision.

| # | Pattern | AST shape / detection | Best target | Notes |
|---|---------|-----------------------|-------------|-------|
| 1 | Widget subtree repeated, differing args | `InstanceCreationExpression` trees (capitalised ctor, named args) equal after abstracting literals/idents; occurs inside `build` or helper | **New widget class** (const ctor, holes -> final fields); fallback `typedef` builder for child holes | Never a helper method returning Widget (loses element identity/const/rebuild boundaries). Lint `avoid_returning_widgets`. |
| 2 | `Widget _buildX(...)` helper methods in one State | `MethodDeclaration` returning `Widget`, private, called >=2x or near-identical siblings | Widget class; if hole = child, take `Widget child`; if hole = callback, `VoidCallback` | Report as "convert" not "dedupe" even with one occurrence when body > ~20 tokens. |
| 3 | StatefulWidget + State boilerplate | `ClassDeclaration extends StatefulWidget` + paired `State<T>`; identical `createState`, `initState`/`dispose` skeleton | **Mixin on `State<T>`** (e.g. `with TickerProviderStateMixin`-style) for lifecycle; base class only if >=3 shared members | Candidate for `StatelessWidget` if State has no fields/setState. |
| 4 | ListView/GridView `itemBuilder` | `NamedExpression itemBuilder:` with `FunctionExpression (ctx, i) => Row/Card/ListTile(...)` | Item **widget class** taking the item model; keep `itemBuilder` as one-liner | Hole = `items[i]` field access -> param of model type -> project-local, not saropa. |
| 5 | Form validators | `FunctionExpression (v) { if (v == null \|\| v.isEmpty) return '..'; ... return null; }` assigned to `validator:` | **Top-level `String? Function(String?)` factory** (`requiredValidator(msg)`), or extension on `String?` returning bool | Pure-string logic -> saropa candidate (check `validation/`, `string/`). Message text = hole. |
| 6 | Async fetch + loading + error | `try { setState(loading=true); await X; } catch { setState(error) } finally { setState(loading=false) }` | **Higher-order wrapper** `withLoading<T>(Future<T> Function() fn, {onStart,onError,onEnd})` | Flutter-agnostic if setState is passed as callbacks. Alternative: `AsyncValue`/`FutureBuilder` for UI side. |
| 7 | try/catch/log wrappers | `TryStatement` whose catch body is only log/print/rethrow/return-default; same catch shape across functions | HOF `runGuarded<T>(fn, {fallback, onError})`; sync + async twin | Check `async/timeout_fallback_utils`, `validation/safe_parse_utils`, `async/observability_utils` first. |
| 8 | Repository CRUD | Methods differing only in table/endpoint/type literal and `fromJson`/`toJson` tear-off | **Generic base class** `Repo<T, ID>` with `typedef FromJson<T>`; mixin per capability (Cacheable) | Pure domain -> project-local always. |
| 9 | JSON mapping | `fromJson`/`toJson` with chains of `json['k'] as T` / `?? default` | Typed accessor extension on `Map<String,dynamic>` (`json.getString('k')`); or code generation (json_serializable / records) when >8 fields | Accessors are universal (`json/`, `map/`); per-class mapping is not. Emit "use codegen" note, not a util. |
| 10 | Stream subscription + dispose pair | field `StreamSubscription? _s`; `_s = x.listen(..)` in init, `_s?.cancel()` in dispose | **Mixin on State** (`SubscriptionsMixin.track(sub)` cancels all in dispose) or `CompositeSubscription` class | Pair detection: same field name assigned in `initState`, cancelled in `dispose` across >=3 classes. |
| 11 | Controller init/dispose | `final c = TextEditingController()` fields + matching `c.dispose()` lines | Mixin owning a list of `ChangeNotifier`s, or Flutter Hooks; report as "boilerplate" low severity | Detect: ctor of type ending `Controller`/`FocusNode`/`Timer` + `.dispose()/.cancel()` in `dispose`. |
| 12 | Navigation / dialog / snackbar | `Navigator.of(ctx).push(MaterialPageRoute(builder: ..))`, `showDialog`, `ScaffoldMessenger.of(ctx).showSnackBar(SnackBar(Text(..)))` | Extension on `BuildContext` (`ctx.pushPage(w)`, `ctx.showToast(msg)`) | Only when >=3 sites; takes `BuildContext` -> project util, or saropa `flutter/` if purely Material-generic. |
| 13 | Formatting / parsing helpers | `DateFormat(..).format`, `int.tryParse(s) ?? 0`, `s.trim().toLowerCase()`, string splits | **Extension on receiver type** (`String`, `num`, `DateTime`) | Highest saropa hit rate; run catalog match (section 4) before proposing. |
| 14 | Collection transforms | `.where().map().toList()`, manual `for` + `map[k] ??= []`, sort by key, sum/min/max loops | Extension on `Iterable<T>`/`Map<K,V>`; or just use existing `groupBy`/`sumBy` | Often "replaceable" (WS-A), not "duplicate". |
| 15 | Provider/Riverpod/Bloc snippets | `context.read<X>().foo()`, `ref.watch(p).when(data:, loading:, error:)`, Bloc `on<E>((e, emit) {emit(Loading); try{..}catch{emit(Failure)}})` | Widget class wrapping `AsyncValue.when` (`AsyncBody<T>`); Bloc: base handler HOF `emitGuarded`; Notifier mixin | Detect by callee names (`when(`, `emit(`, `ref.watch`). Never saropa (framework dep). |
| 16 | Platform-channel wrappers | `MethodChannel('..').invokeMethod<T>('m', {..})` + `on PlatformException` | Single typed wrapper class per channel; HOF `invokeSafe<T>` | Project-local; plugin-specific. |
| 17 | Magic constants / repeated literals | Same `EdgeInsets.all(16)`, `Duration(milliseconds: 300)`, `Color(0xFF..)`, string keys across files | `const` constants / design-token class; `extension type` for strongly typed ids/keys | Detect literal multiset (not clones): >=4 uses, >=3 files. |
| 18 | Result/state unions | Repeated `bool isLoading; String? error; T? data` field triples; `if (x == null) ... else ...` switch ladders | **Sealed class** (`Loading/Failure/Data`) or record; `switch` exhaustiveness | Suggest sealed class only when 3+ classes share the triple. |

## 2. Rule for choosing the extraction target (decision order, first match wins)

1. Cluster root is a widget-returning expression/method -> **widget class** (never helper method). Holes of type `Widget`/builder -> fields or `typedef` callbacks; literals -> `const` fields.
2. Statements wrap a *variable body* (try/finally, loading flags, retry, lock, timing) -> **higher-order function**; body hole is `FutureOr<T> Function()`. Signal: anti-unifier hole is a whole statement list / `FunctionExpression`.
3. Pairs acquired in one lifecycle method and released in another (`initState`/`dispose`, `listen`/`cancel`, `addListener`/`removeListener`) -> **mixin on `State<T>`** (or `Disposable` helper). Signal: matching ctor/dispose names spanning two methods of the same class.
4. Hole 1 is the receiver (a parameter used as `$0.member...` chain, first-use) and its type is a core type (`String`, `num`, `DateTime`, `Iterable`, `Map`, `Uri`, `Duration`) -> **extension method** on that type; nullable receiver -> extension on `T?`. Existing `UtilSuggestion.extensionForm` covers this.
5. Receiver is a domain type used by >=3 clusters -> **extension on the domain type** in the project, or a base class if members include state.
6. Whole classes/method sets duplicated with a type/endpoint hole -> **generic base class or mixin** (>=3 members shared) else generics on a top-level function.
7. Only literals differ and cluster is data -> **const / enum / record**; many fields mapped by hand -> **code generation** note.
8. Strongly-typed primitive wrappers (ids, units) repeated validation -> **extension type**.
9. Else **top-level function** with callback params (`typedef` if signature reused >=2x).

Tie-breakers: prefer fewer new public symbols; prefer extension over function when receiver named naturally; widget class over mixin when output is UI; avoid base classes unless >=3 occurrences and a common supertype already exists (inheritance is the costliest target).

## 3. Universality score (0-100) - where does it live?

Computed per cluster/suggestion; add `universality`, `home` to `UtilSuggestion.toJson`.

| Signal | Points |
|--------|--------|
| All parameter/return types are core (`dart:core/async/convert/math`, generics `T`) | +30 |
| Receiver is a core type (extension candidate) | +15 |
| No project imports, no project type names, no `package:flutter` in snippet | +20 (Flutter-only but no domain types: +10, goes in `lib/flutter/`) |
| Occurs in >=3 distinct files/modules (or >=2 projects via baseline) | +10 |
| A short verb-like name exists (anti-unifier name candidate resolves without domain nouns) | +10 |
| Body free of string literals containing domain words (UI copy, route names, endpoints, table names) | +10 |
| Side-effect-free or side effects only via callbacks | +5 |
| Penalties: references private fields (-30), `BuildContext`/`State` (-20 for saropa), project-defined annotation/enum (-25), depends on `build` scope (-15) | |

Thresholds: **>=70 -> saropa_dart_utils candidate**; **35-69 -> project-local util** (suggest `lib/utils/` or `lib/src/<feature>/`); **<35 or a "boilerplate" pattern (#3, #11, #15, #16, #18) -> "not a util"**: report as refactor hint (widget class/mixin/codegen), no util proposal. Cap `home=saropa` at `review` safety; never `safe`.

## 4. Overlap check against existing saropa_dart_utils

Reuse WS-A catalog (`assets/catalog/*.json`, generated from `lib/` + `CAPABILITIES.md`; ~2600 symbols, 476 files). For a cluster with suggestion S:
1. **Exact/struct match**: hash S.body's canonical stream with the catalog `pattern` (WS-A matcher). Hit -> kind `replaceable`, not `duplicate`; proposal "use `X`".
2. **Near-match (Type-3)**: winnow catalog entries' expanded bodies (index `lib/` function bodies once, cache by file hash). Jaccard of k-grams >= 0.6 AND receiver/type-signature compatible (same receiver, return type, arity +-1) -> "existing util `retryWithBackoff` covers this with params `maxAttempts`, `delay`". Map the cluster's anti-unifier holes onto the util's parameters; if every hole maps, emit a `review` fix with the call; if some are unmapped, emit hint with the gap ("missing: onError callback").
3. **Semantic keyword fallback**: tokens of the suggested name + CAPABILITIES descriptions (BM25 over symbol+description) restricted to the same category dir (`async/`, `validation/`, `iterable/`, `string/`, `json/`, `map/`, `flutter/`). Top-3 shown as "similar existing utils" with their `import`.
4. Known high-overlap areas to seed: pattern 6/7 -> `async/timeout_fallback_utils`, `async/retry_utils`, `validation/safe_parse_utils`, `validation/guard_utils`; 10 -> `async/debounce_utils` `throttleCancelable` (cancel-on-dispose), `CancelableCallback`; 5 -> `validation/*`; 9/13/14 -> `json/`, `map/`, `string/`, `iterable/*_extensions.dart`, `datetime/`; 17 colours -> `flutter/color_extensions.dart`; 6 concurrency variants -> `IdempotentAsyncUtils`, `AsyncMutexUtils`.
5. Decision: overlap >= 0.8 -> never propose new util (report "replaceable"); 0.5-0.8 -> propose extending the existing util with an optional param (note in finding); < 0.5 -> new util allowed.

## 5. Proposing a NEW saropa_dart_utils contribution

Conventions observed in the repo: one file per topic named `<topic>_utils.dart` (static/top-level API) or `<receiver>_<topic>_extensions.dart` (extensions); under `lib/<category>/` (categories: async, string, iterable, list, map, datetime, num, json, parsing, validation, flutter, ...); file starts with a `///` one-line description (+ roadmap id) then `library;`; imports are `dart:` `show`-limited; every public member has a `///` doc ending with `/// Audited: <date>`; named constants for error text (`_kErr...`); guard args with `ArgumentError`; typed locals, no dynamic. Tests live at `test/<category>/<file>_test.dart` using `flutter_test`, `group('<Type>')` / `test(...)`, importing the file under test via `package:saropa_dart_utils/...`. New files must be exported from `lib/saropa_dart_utils.dart` (guarded by `test/barrel_exports_test.dart`) and regenerated into `CAPABILITIES.md` via `tool/gen_capabilities.dart`; add a `CHANGELOG.md` entry.

Proposal record (add to the finding as `fix.contribution`, emitted only when `home=saropa`):
```json
{ "name":"withLoading", "kind":"function|extension|class",
  "receiver":"Future<T> Function()|String?|Iterable<T>", "file":"lib/async/loading_wrapper_utils.dart",
  "testFile":"test/async/loading_wrapper_utils_test.dart",
  "doc":"/// Runs [body], calling [onStart]/[onEnd] around it and routing failures to [onError].\n/// Audited: <date>",
  "signature":"Future<T?> withLoading<T>(Future<T> Function() body, {void Function()? onStart, void Function()? onEnd, void Function(Object, StackTrace)? onError})",
  "body":"<anti-unified body>", "occurrences":[...], "universality":82,
  "overlap":{"closest":"async/timeout_fallback_utils.dart#timeoutWithFallback","score":0.31},
  "testStub":"group('withLoading', () { test('calls onStart then onEnd', ...); test('routes error to onError and still calls onEnd', ...); });" }
```
Naming rules: verb-first for functions (`withLoading`, `runGuarded`), `is/has/to/or` prefixes for extension members, avoid domain nouns; file name = `<topic>_utils.dart` for functions/classes, `<type>_<topic>_extensions.dart` for extensions; pick the category from the receiver type, else from the dominant import (`dart:async` -> async, `dart:convert` -> json/parsing). Test stub generation: one `test` per distinct hole value seen in the cluster (these are free real-world cases), plus null/empty/edge case per core receiver type, plus error-path test for HOFs.

## 6. Implementation hooks (WS-B)

- Add `ClusterProfile` computed from the first `CloneBlock`'s AST: root node kind (`InstanceCreation` of widget-like ctor, `TryStatement`, `FunctionDeclaration`, `MethodDeclaration` in class extending `State`/`StatelessWidget`), hole kinds from `anti_unifier` (literal, identifier, expression, statement-list, function-expression), receiver type guess (first parameter use-site) and import set of the file(s).
- `suggestTarget(profile)` implements section 2; `scoreUniversality(profile)` section 3; both pure and unit-testable with fixtures under `tool/scanner/test/fixtures/` (one per table row: widget repeat, loading wrapper, dispose pair, validator, JSON accessor).
- Output: extend `UtilSuggestion` with `target` enum (`widgetClass|hof|mixin|extension|baseClass|constant|extensionType|codegen|function`), `universality`, `home` (`saropa|project|none`), `overlap`. Severity: `home=none` is `info`; widget-class conversions `warning` only when >=3 occurrences.
- False-positive guards: skip generated files (`*.g.dart`, `*.freezed.dart`), `part of` files, test files by default; do not cluster across different `State` base types for mixin suggestions; require >=2 identical dispose/cancel tails for pattern 10/11.
