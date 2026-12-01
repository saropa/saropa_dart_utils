# 02 - Managing variability between clones

Scope: how `anti_unifier.dart` should turn N similar blocks into ONE proposed shared function,
and when it must refuse. Status: design. No code changed.

## 1. Where we are today
`suggestUtil` does flat token-level first-order AU: requires equal token length (`aligned`), holes
merged by value-tuple, params typed by literal kind else `dynamic`, all positional, no defaults, no
control-flow/async/closure/return analysis, no cost gate. This doc adds the rest.

## 2. Anti-unification on Dart ASTs
Work on the normalized AST (analyzer `AstNode`), not tokens. `AU(a1..aN)` returns a template
node + substitution `sigma: Hole -> [v1..vN]`.
- First-order AU (Plotkin/Reynolds lgg): same node kind and same arity -> recurse into
  children; otherwise create hole `?h` over the whole subtree pair. Holes with identical
  value-tuples across positions are merged (already done) - this is "variable sharing" and
  is what keeps the param count low.
- Leaf holes: literal (`int/String/bool/double/null/enum-case`), identifier (variable,
  method/function name, property, type name), operator (`+` vs `-`).
- Higher-order AU (pattern-restricted, Miller patterns): a hole may be applied to local
  variables bound in the template, `?h(x, y)`. In Dart that is a function-typed param whose
  arguments are the in-scope locals. Use when the differing subtree references variables
  bound INSIDE the extracted region (lambda params, loop vars, `final` locals). Restrict
  to patterns (args are distinct bound vars) so the result is unique and cheap.
- Generalise only at expression/statement/type boundaries: never hole an operator-in-the-middle
  of a binary expr unless every occurrence shares both operands (then `?op` = callback or enum).
- Alignment: N-way, pivot on the medoid; when sibling lists differ in length use LCS over
  statement hashes (Section 6). Cost cap: O(sum n^2) per cluster, N <= 8, else sample.
- Output = template + hole table: `Hole{kind, valuesPerOccurrence, boundVarsInScope,
  typeEvidence, pathInTree, controlFlowKind}` feeding the classifier (Section 8).

## 3. Hole -> parameter
| Differing thing | Becomes | Notes |
|---|---|---|
| literal (same kind) | positional/named param of that type | `num` if int+double mix |
| enum case / const ref | param typed as the enum / const type | not String |
| identifier (local, field) | param (value) if same type; else callback getter | closure-capture, Sec 7 |
| method/property name on same receiver type | callback `R Function(T)` | or tear-off arg |
| type argument / declared type | generic `<T extends Bound>` | Sec 5 |
| lambda / function literal | function-typed param `R Function(A)` | infer R, A from body |
| operator | `bool`/enum only if 2 values and rare; else callback | prefer callback |
| statement list | optional callback / hook | Sec 6 |
| whole expression subtree | `R Function()` thunk if lazy semantics matter, else value | side effects/short-circuit force thunk |
Rules: pass a thunk (not a value) when the expr has side effects, is expensive, or sits under
`?.`, `??`, `&&`, `||`, ternary, or a loop (evaluation count/order must be preserved).

### Positional vs named vs optional
- Order params by first source position. <=2 params and all distinct types -> positional.
- >=3 params, or any two with the same type, or any bool/optional -> named.
- Default value = MODE of values across occurrences if share(mode) >= 0.5 AND mode count >= 2
  (ties: first occurrence order, then lowest-risk value). Param with a default is optional
  (`{T x = mode}`), occurrences that use the mode drop the arg at the call site.
- No majority (every occurrence distinct, or tie at 1) -> `required` named param, no default.
- Default must be a compile-time constant; if not (e.g. `DateTime.now()`), make it nullable
  `T? x` and `x ?? <expr>` in body, or keep required.
- Nullable optional (`T?`) only when some occurrence passes/handles `null`.
- Param name: from callee-arg/label hint (existing `_hintName`), else identifier of first
  occurrence, else `kind+idx`. Never emit `value3` if a nearby named-arg label exists.

## 4. Async, sync, null-safety, receivers
- Mixed `async`/sync bodies: if any occurrence `await`s, extracted fn is `Future<R>` with
  `async`; sync-only call sites would change semantics (microtask), so refuse unless every
  call site is already in an async context (or all are `async`). `Future<T>` vs `T` return
  difference alone -> two functions, or refuse.
- `Stream` vs `Future` (await-for/yield vs await): refuse (different protocol). Same-protocol
  `async*` clones merge normally; `yield` becomes part of the template, not a hole.
- `Future.then(cb)` vs `await`: normalise to await first; else refuse.
- Null-safety variants (`x!` vs `x ?? d` vs `x?.m()` vs guard `if (x == null) return`): these
  are semantic, not cosmetic. Merge only if the difference is one hole of expression kind
  whose values are all of the same nullability; otherwise treat as Branch variance (Sec 7).
- Receivers: `this.f` vs param `o.f` vs static `C.f` -> make receiver an explicit param
  (`T self`) or extension method if all receivers share a type; static vs instance mix
  -> top-level fn with receiver param. Private member access (`_x`) across classes/libraries
  -> refuse (cannot be reached from a shared util) unless same library.
- `super.` / `this` leaking -> must be passed as callbacks or refuse.

## 5. Generics
Hole kind=type: collect the set of concrete types. Bound = least upper bound of types
(`num` for int/double, `Comparable<T>` if the body calls `compareTo`, `Object` if only `==`,
`hashCode`, `toString`). Add a bound only if the body uses a member of it. Emit `<T extends B>`
and use `T` in params/returns; if the type appears only in one param and the return, infer from args.
Reject if LUB is `Object?`/`dynamic` AND the body needs members (would need `dynamic` -> smell),
or if the type is used in `is`/`as`/constructor calls (`T()` illegal; take a factory callback
or `Type`). Collections: hole in element type -> `List<T>` param, not `List<dynamic>`.

## 6. Type-3 gaps (inserted/deleted statements)
After statement-level LCS alignment, classify each unaligned run:
- Single-occurrence extra run at one position (others have none): optional hook
  `void Function(Ctx)? onX` called at that point; call sites without it omit it.
- Run differs across all occurrences, same position, same inputs/outputs: callback param
  `R Function(A..)` (HOAU with bound locals as args).
- Gap straddles the clone (shared prefix + shared suffix, variable middle): split into TWO
  functions `prefixPart()` / `suffixPart()` OR a single function taking the middle as a
  callback ("template method"). Prefer 2 functions when middle declares locals used by suffix
  (callback would have to return them -> record) and the middle is >40% of LOC.
- Gap at start/end only: shared function is the common core; occurrences keep their extras
  outside the call. Cheapest, preferred.
- >2 gaps or gap LOC > shared LOC: refuse (these are two different algorithms).

## 7. Divergent branching, closures, control flow
Branch variance (differing `if/else`, `switch`, ternary, early `return`, `try/catch`):
1. Differ only in a leaf value inside a branch -> ordinary hole.
2. One occurrence has an extra branch arm/guard, others don't:
   - arms are pure data selection -> param (value) or `Map`/enum lookup.
   - exactly 2 variants, the branch is 1-3 LOC each, flag would be used once -> `bool` named
     flag (permitted, counts 2 toward budget).
   - 3+ variants (switch over kind) -> `enum` or sealed type param if the set is closed;
     else strategy callback.
   - arms contain >3 statements, or differing side effects/exception policy -> strategy callback
     (`R Function(Ctx)`) so the shared fn keeps only the invariant skeleton.
3. `try/catch/finally` differing in catch type, handler body, or rethrow: handler becomes
   `onError` callback; differing catch TYPE -> refuse unless generic `catch (e)` is semantically
   equal. Presence/absence of try -> refuse (changes exception contract).
4. Early `return` inside region: extracted fn must return a signal. 1 exit with value -> return
   it. Return-or-continue -> return nullable / sealed `Result`, caller does
   `final r = f(); if (r != null) return r;`. Mixed `return` vs fallthrough where the caller
   code after differs -> refuse unless hoistable.
5. `break`/`continue` targeting a loop OUTSIDE region -> return enum `LoopAction`; or refuse.
   `await`/`yield`/`throw`: `await` -> async fn (Sec 4); `yield` -> refuse if region is in
   sync*/async* and ambiguous; `throw` is fine (propagates) but a `throw` that was caught by an
   outer `try` outside the region changes behaviour only if the call remains inside the same try (it does).
6. Captured variables / closures: any local declared outside region and read inside -> param;
   read inside a callback hole -> pass as callback arg. Local mutated inside region and read after
   -> returned (single: return it; multiple outputs: record `(a: x, b: y)`). Mutated field/global
   state -> allowed only if all sites mutate the same target; else pass target as param or refuse.
   Variables declared in the region and used after it -> outputs. Mutable collection mutated in place: pass the collection.
Flag-smell guard: a `bool` param that selects between two different bodies (not values) is a
smell; cap at 1 behaviour-bool per function, 0 if the branch is >5 LOC (use strategy/refuse).

## 8. Variance classifier (pseudocode)
```
classify(hole h, occurrences O):
  if h.kind in {literal, constRef}:           return VALUE(type=lub(h.types))
  if h.kind == type:                          return GENERIC(bound=lubUsedMembers(h))
  if h.kind in {ident, expr}:
      if h.reads(boundVars) or h.subtree.hasCall: return CALLBACK(args=h.boundVars)
      return VALUE
  if h.kind == lambda:                        return CALLBACK(sig=inferSig(h))
  if h.kind == stmtRun:
      if h.presentIn < |O|:                   return HOOK_OPTIONAL
      if h.boundary is start|end:             return TRIM_CORE
      return h.writesLocalsUsedAfter ? SPLIT2 : CALLBACK
  if h.kind == branch:                        # if/switch/ternary/try/return shape differs
      if h.hasTryDiff or h.hasAsyncDiff or h.loopEscape: return REFUSE
      v = h.variantCount; loc = h.maxArmLoc
      if v == 2 and loc <= 3:                 return FLAG
      if v >= 3 and h.closedSet and loc <= 3: return ENUM
      if loc <= 12 and v <= 4:                return STRATEGY
      return REFUSE
  return REFUSE
param(h) = shape(h, default = mode(h.values) if share>=.5 && count>=2 else required)
```
Flowchart: aligned?-no-> Sec 6 gap classes -> too many gaps? REFUSE.
yes -> for each hole classify -> any REFUSE? stop -> hazards (async/escape/private/mutation)
-> build signature -> budget check (Sec 9) -> score -> emit / suppress / downgrade to "note".

## 9. Parameter budget and cost model
Budget: total params <= 4 (ideal <= 3); callbacks <= 2; flags <= 1; generics <= 1;
outputs (record fields) <= 2. Over budget -> REFUSE or suggest a parameter object (class/record)
only if the same 3+ values travel together in >=2 other places.
Signature complexity (SC): `1.0*valueParams + 1.5*optional/namedExtra(0.5 each) + 2.5*callback
+ 3*flag + 2*generic + 2*extraOutput + 1.5*asyncBridge + 4*thunkNeeded + 3*splitFunction`.
Net benefit (NB, in "LOC-equivalents"):
`NB = (N-1)*L_body - N*callCost - defn - 3*SC - R`
- `L_body` = LOC of shared template, `callCost` = 1 + 0.5*explicitArgs (args that differ from default),
  `defn` = 3 (signature+braces+doc), `R` = risk: 2*hazards + 0.1*N for cross-file/import cost.
Score `S = clamp(NB / (N*L_body), 0, 1) * similarity * sqrt(min(N,6)/2)`; suggest if
`NB >= 6 && S >= 0.35`; "weak" tier at `0.2..0.35` (note only, no signature); else suppress.
Hard refusals: params > budget; any REFUSE hole; callback + flag both >1; SC > 0.6 * (N-1)*L_body;
body < 4 LOC with >2 params; call-site count > 0 args that are all lambdas bigger than the body.

## 10. Examples (before -> after)
1. Literal holes -> named params with default (mode 0.2 appears 3 of 4).
   `Padding(padding: EdgeInsets.all(8))` x4 vs `.all(16)` -> `Widget pad(Widget c, {double v = 8})`... mode=8 default.
2. Differing identifiers w/ same type: `user.name.trim().toLowerCase()` / `org.title...` ->
   `String norm(String s) => s.trim().toLowerCase();` (hole is the whole receiver chain prefix).
3. Differing callbacks: `list.where((e) => e.age > 18).map(f1)` vs `... .map(f2)` ->
   `List<R> adults<R>(List<P> l, R Function(P) f) => l.where((e) => e.age > 18).map(f).toList();`
4. Generics: `int parseOr(String s, int d)` / `double parseOr(String s, double d)` ->
   `T parseOr<T extends num>(String s, T d, T Function(String) p)`; bound `num` since body uses `num` ops only.
5. Type-3 optional hook: clone A has extra `log('start')` mid-body ->
   `void run(Job j, {void Function(Job)? onStart}) { ...; onStart?.call(j); ... }`.
6. Split around variable region (shared prelude+epilogue, middle differs, writes `total`):
   `final d = _open(); <A|B middle>; _close(d, total)` -> two funcs `_open`/`_close`; middle stays inline.
7. Bool flag (2 variants, 1-line arms): `if (desc) a.sort(cmp) else a.sort((x,y)=>cmp(y,x))` ->
   `void sortBy<T>(List<T> a, Comparator<T> cmp, {bool descending = false})`.
8. Enum over closed switch (3 arms, single-line): `switch(kind){case csv: sep=','; case tsv: sep='\t'; case psv: sep='|';}`
   -> `String join(List<String> r, Delim d) => r.join(d.sep);` (arm is data -> field on enum, no flag).
9. Strategy callback for try/catch handler difference:
   `try{ return fetch(u);}catch(e){ log(e); return null;}` vs `...catch(e){ return cached;}` ->
   `Future<T?> guarded<T>(Future<T> Function() op, {T? Function(Object)? onError})`.
10. REFUSE (examples that must not be suggested): (a) sync vs `async` bodies with await; (b) 3
   behaviour flags + 2 lambdas (SC explosion); (c) one site `return`s from outer fn inside the
   region, others fall through; (d) access to `_privateField` of different classes; (e)
   `try` present in one and absent in others. Emit nothing, or a Type-3 "review diffs" note.
Output-multiple case (record): `final a=..; final b=..;` read after region ->
`({int a, String b}) compute(In i)`; call site destructures `final (:a, :b) = compute(i);`.

## 11. Hooks
Add `ast_anti_unifier.dart` (Hole table); keep `suggestUtil` as facade + token fast path. Extend
`CloneParameter` (isNamed, isRequired, defaultValue, kind) and `UtilSuggestion` (refusalReason, score).
Knobs: maxParams=4, maxCallbacks=2, allowFlags=1, minNetBenefit=6. One fixture per example + negatives.
