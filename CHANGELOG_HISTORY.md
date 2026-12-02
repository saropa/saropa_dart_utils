# Changelog History

<!-- cspell:disable -->

Archived changelog entries for earlier **saropa_dart_utils**. For current releases, see [CHANGELOG.md](./CHANGELOG.md).

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

**pub.dev** - [saropa_dart_utils](https://pub.dev/packages/saropa_dart_utils)

---

## [1.5.1] - 2026-06-11

Exact length (meters ↔ feet) and weight (kilograms ↔ pounds) unit conversions with full-precision factors, plus English string formatters that handle the 12-inch carry boundary, negative values, and non-finite input.
[log](https://saropa.com/developers/saropa-dart-utils/changelog/1.x/#v1-5-1)

### Added

- `LengthConversionUtils` / `WeightConversionUtils` in `lib/num/unit_conversion_utils.dart`: dependency-free `convert*` primitives (NaN/infinity propagate) and `*ToString` formatters. `feetToString` carries rounded inches into feet so it never renders "12 inches", signs negative heights, and falls back safely on NaN/∞.
- **`String.preventOrphans({int minWrapChars = 4})`** ([string_wrap_extensions.dart](lib/string/string_wrap_extensions.dart)) — typography helper that swaps a breaking space for a non-breaking space (U+00A0) wherever a wrap there would strand a token shorter than `minWrapChars` (a lone `…`, `I`, `(5)`, `the`). Symmetric rule (fuses when EITHER adjacent token is short, anywhere in the line), idempotent, pure-Dart with no dependencies. Splits on a single ASCII space only; code-unit length, not grapheme width.

### Internal

**Documentation**

- Added inline WHY comments inside `LruLfuCacheUtils._evict` ([lru_lfu_cache_utils.dart](lib/collections/lru_lfu_cache_utils.dart)) for the scan, tie-break, and empty-map guard — resolves the publish-audit sparse-comments flag.

**Tests**

- Filled the migrated-util coverage gaps harvested from Saropa Contacts ([TEST-COVERAGE-migrated-utils-from-contacts.md](plans/history/2026.06/2026.06.11/TEST-COVERAGE-migrated-utils-from-contacts.md)): added a `weekOfYear` group (previously untested — only `weekNumber`/`numOfWeeks` were covered) including the documented week-0 boundary; precomposed- and decomposed-accent cases for `String.removeLastChars` (the decomposed case documents that it actually trims by grapheme cluster via `substringSafe`, not by code unit); four/five-element Oxford-comma cases for `List<String>.joinDisplayList`; and `debounceAfterFirst` late-consumer regression + upstream-cancel-on-consumer-cancel cases for `StreamDebounceExtensions`. `MonthUtils`/`WeekdayUtils` were already fully covered, and the harvested nullable-element `joinDisplayList` cases do not apply (the extension is on `List<String>`).


---

## [1.5.0]

Ten advanced algorithm utilities from the roadmap-to-700 batch — quote-aware text folding, language detection, TF-IDF keyphrases, line-based redline diffs, Gale–Shapley stable matching, hierarchical clustering, HyperLogLog distinct counts, Pareto frontiers, time-decayed counters, and an LRU/LFU hybrid cache — each its own tree-shakeable file so apps pull in only what they use.
[log](https://saropa.com/developers/saropa-dart-utils/changelog/1.x/#v1-5-0)

### Added

- **`foldText` / `unfoldText` / `FoldOptions`** ([text_fold_utils.dart](lib/string/text_fold_utils.dart)) — quote-aware hard-wrap and unwrap for email-reply text: `foldText` wraps each line to `FoldOptions.width` while repeating the leading quote prefix (`> `, `> > `) on every continuation; `unfoldText` merges soft-wrapped continuations back into one logical line per quote level. Words longer than the available width are emitted whole (never split — no infinite loop), blank lines are paragraph boundaries, and quote-depth changes are join boundaries. Roadmap #412.
- **`detectLanguage` / `LanguageGuess`** ([language_detect_utils.dart](lib/string/language_detect_utils.dart)) — best-effort dominant-language detection over a short string using character-trigram out-of-place rank distance against six compact built-in profiles (en/es/fr/de/it/pt). Returns the closest match with a `0..1` confidence, or `null` when the text is too short (fewer than 3 trigrams) to decide. Heuristic, no data files, Unicode-safe. Roadmap #428.
- **`extractKeyphrases` / `Keyphrase` / `KeyphraseOptions`** ([keyphrase_utils.dart](lib/string/keyphrase_utils.dart)) — TF-IDF keyphrase extraction over a single document against a corpus, returning the top-K ranked phrases (optional bigrams). Smoothed IDF guards the single-doc div-by-zero case; built-in English stopword filtering; deterministic tie-breaking. (`termFrequencies` is also defined here but hidden from the barrel — the established `text_similarity_utils` export keeps that name; import the file directly to use this one.) Roadmap #432.
- **`redlineDiff` / `RedlineEntry` / `RedlineOp`** ([redline_utils.dart](lib/string/redline_utils.dart)) — line-based track-changes diff: an LCS alignment classifies each line as unchanged / added / removed / changed (adjacent remove+add runs paired into `changed`), each entry carrying its old and new line numbers. Immutable result, built for diff UIs. Roadmap #433.
- **`stableMatching` / `StableMatchingPrefs`** ([stable_matching_utils.dart](lib/collections/stable_matching_utils.dart)) — proposer-optimal Gale–Shapley stable matching from two-sided strict preference lists. Handles unequal set sizes and incomplete lists (unranked parties stay unmatched), and throws `ArgumentError` on malformed input. Roadmap #448.
- **`hierarchicalCluster` / `cutClustersByCount` / `cutClustersByDistance` / `ClusterLinkage`** ([hierarchical_cluster_utils.dart](lib/collections/hierarchical_cluster_utils.dart)) — agglomerative hierarchical clustering on numeric vectors with single / complete / average linkage (Lance–Williams updates), producing a dendrogram you can cut at K clusters or a distance threshold. Default Euclidean distance, pluggable via `VectorDistance`. Small-N intent (naive O(n³)). Roadmap #450.
- **`HyperLogLogUtils`** ([hyperloglog_utils.dart](lib/collections/hyperloglog_utils.dart)) — HyperLogLog-lite approximate distinct count: configurable precision (`2^p` registers), register-of-leading-zeros over a SplitMix64-mixed hash, harmonic-mean estimator with linear-counting small-range correction, and a pure register-wise `merge`. Roadmap #454.
- **`paretoFrontier` / `ParetoOptions` / `ParetoDirection`** ([pareto_frontier_utils.dart](lib/collections/pareto_frontier_utils.dart)) — Pareto frontier (dominance filtering) over 2–3 objectives with per-dimension minimize/maximize directions; returns the non-dominated set in original order, retaining duplicates and all-equal points. Roadmap #463.
- **`TimeDecayCounter`** ([time_decay_counter_utils.dart](lib/collections/time_decay_counter_utils.dart)) — exponential time-decayed counter with O(1) memory via lazy decay (stored value + last-updated millis), a configurable half-life, and explicit injected timestamps (no wall-clock reads, fully deterministic). Defends against out-of-order timestamps. Roadmap #479.
- **`LruLfuCacheUtils`** ([lru_lfu_cache_utils.dart](lib/collections/lru_lfu_cache_utils.dart)) — bounded cache with hybrid eviction: lowest frequency first, least-recently-used as the tie-breaker. `get`/`put`/`remove`/`length`, with documented behavior for capacity 0/1 and key updates. Roadmap #480.

---

## [1.4.1]

Small ergonomic utilities pulled from the Saropa Contacts adoption review — trailing-character trim, an integer-string predicate, and a natural-language Oxford-comma list join — so the app can delete its hand-rolled local copies.
[log](https://saropa.com/developers/saropa-dart-utils/changelog/1.x/#v1-4-1)

### Added

- **`String.removeLastChars(int count)`** ([string_manipulation_extensions.dart](lib/string/string_manipulation_extensions.dart)) — drop the last *N* characters, bounds-safe: a zero/negative `count` is a no-op and a `count` at or above `length` returns `''` rather than throwing — so consumers stop hand-rolling the `substring(0, length - n)` guard (Saropa Contacts carried exactly this in `string_utils_local.dart`). Generalizes the existing single-character `removeLastChar`. Counts UTF-16 code units like `String.length`, not graphemes (documented). ENH-001.
- **`String.isNumber`** ([string_number_extensions.dart](lib/string/string_number_extensions.dart)) — a getter that is `true` when the string parses as an integer via `int.tryParse`, so consumers stop writing `int.tryParse(s) != null` inline. Stricter than the existing `isNumeric()` (which parses as `double`): a decimal (`'4.2'`) or scientific-notation (`'1e3'`) value is `false` here but `true` for `isNumeric()`. Inherits `int.tryParse`'s rules — accepts a leading sign and `0x`/`0X` hex prefix, trims surrounding whitespace, and returns `false` for a magnitude that overflows the native 64-bit `int`. ENH-002.
- **`List<String>.joinDisplayList(...)`** ([list_string_extensions.dart](lib/list/list_string_extensions.dart)) — join strings into the natural-language form (`'Alice'`, `'Alice and Bob'`, `'Alice, Bob, and Carol'`) instead of `join()`'s bare `a, b, c`. Trims each entry and drops blank/whitespace-only ones, de-duplicates by default (`isUnique`, via the existing `toUnique`), and returns `null` — not `''` — for an effectively-empty input so callers can distinguish "no items". The three joiners (`joiner` / `doubleJoiner` / `lastJoiner`, the last defaulting to the Oxford comma `', and '`) are named params for locale/style control. Reuses `toUnique` + `takeSafe`. ENH-003.
- **`Iterable<T>.randomElement({int? seed})`** ([iterable_extensions.dart](lib/iterable/iterable_extensions.dart)) — the existing no-arg `randomElement()` gains an optional `seed`, so the pick can be made deterministic (same seed + same iterable → same element) for reproducible demo data and stable widget tests. Routes through the library's own `CommonRandom` RNG, replacing the bare `dart:math` `Random()`. Default (no seed) behavior is unchanged — still a fresh pick each run. Picks by `elementAt`, so the iterable is not materialized to a list. ENH-004.
- **`String?.compareStringNullable(...)`** ([string_compare_extensions.dart](lib/string/string_compare_extensions.dart)) — a null-tolerant string comparator, the counterpart to the existing `compareDateTimeNullable` for `DateTime?`. Sorting a `List<String?>` (or objects by a nullable string field) no longer needs a hand-rolled `(a ?? '').compareTo(b ?? '')`. Mirrors the DateTime convention — `null` sorts **before** non-null by default — with a `caseSensitive` flag (default case-insensitive) and a `nullsLast` flag to push `null`s to the end. Comparison is `String.compareTo` (UTF-16 code unit, not locale collation; documented). New file, exported from the barrel. ENH-005.
- **`StreamDebounceExtensions<T> on Stream<T>` — `debounce` / `debounceDistinct` / `debounceAfterFirst`** ([stream_debounce_utils.dart](lib/async/stream_debounce_utils.dart)) — the existing top-level `debounceStream` function gains a chainable extension form so reactive pipelines read as `stream.debounce(d).map(...)`. Plus two variants a database-watch UI needs: `debounceDistinct(d, {equals})` debounces **and** suppresses unchanged values, and `debounceAfterFirst(d)` emits the **first** value instantly then debounces the tail — the correct shape for a `.watch()` stream (Drift, Isar `fireImmediately: true`) where the initial render must be instant but bulk writes should coalesce. `debounceStream` is unchanged (back-compat); its deferred-listen single-subscription controller — which guarantees a late subscriber still receives the first emission (a fixed perpetual-spinner bug) — is now shared by all variants and has a dedicated regression test. ENH-006.
- **`MonthWeekdayUtils.nthWeekdayOfMonth` / `lastWeekdayOfMonth`** ([month_weekday_utils.dart](lib/datetime/month_weekday_utils.dart)) — static `(year, month)`-keyed weekday-occurrence helpers, the no-seed counterpart to the existing `DateTime.getNthWeekdayOfMonthInYear` instance extension. Calendar-construction code (DST rules, holiday tables) computes occurrences for an arbitrary year/month with no seed `DateTime` to hang the instance call on; these take the year/month explicitly. `nthWeekdayOfMonth(year, month, n, weekday)` returns the *n*th weekday or `null` when it does not exist (a 5th Friday in a 4-Friday month), guarding out-of-range `n`/`month`/`weekday` so an invalid argument can't compute a neighboring month; `lastWeekdayOfMonth(year, month, weekday)` ("last Sunday of October") has no prior equivalent — the extension only counts from the start. Reuses the instance algorithm for the nth case. New file, exported from the barrel. ENH-007.
- **`parseCsv` + `CsvParseResult` / `CsvRowError`** ([csv_parse_utils.dart](lib/parsing/csv_parse_utils.dart)) — an error-accumulating multi-line CSV parser layered over the existing single-line `parseCsvLine`, for user-facing imports that must report every bad row rather than abort on the first. Splits on `\n` (strips trailing `\r`, skips blank lines), and sends a row to `result.errors` (with 1-based line number, raw line, and reason) instead of `result.rows` on an unterminated quote (odd `"` count) or a column-count mismatch — the expected width coming from `expectedColumns` or, when `hasHeader` is true, the header row. ENH-008 (part 1).
- **`retryWithPolicy` gains `retryIf`** ([retry_policy_utils.dart](lib/async/retry_policy_utils.dart)) — a `bool Function(Object error)? retryIf` predicate so only transient failures are retried; returning `false` rethrows immediately without consuming the remaining attempts, the delay, or firing `onRetry` (which already existed). `retryWithJitter` is intentionally untouched. ENH-008 (part 2).
- **`partialRatio` / `tokenSortRatio` / `tokenSetRatio`** ([fuzzy_search_utils.dart](lib/string/fuzzy_search_utils.dart)) — fuzzywuzzy-style standalone string-similarity scores in `[0, 1]`, so a consumer doing single-best-match selection with its own threshold can compute these directly and drop the external `fuzzywuzzy` dependency. (The per-result `score` on `fuzzySearch` was already public — this adds the missing ratio *variants*.) `partialRatio` slides a window for the best substring alignment (`'New York'` vs `'New York City'` → 1.0); `tokenSortRatio` sorts tokens first for order-insensitivity; `tokenSetRatio` compares the shared token core against each side's remainder (forgiving of extra words). All case-insensitive, reusing `LevenshteinUtils.ratio`. ENH-008 (part 3).

### Internal

**Tests**

- **`CsvRowError` direct-construction coverage** ([csv_parse_utils_test.dart](test/parsing/csv_parse_utils_test.dart)) — adds a `CsvRowError` test group asserting all three fields (`lineNumber`, `line`, `message`) and `toString()`. The prior `parseCsv` tests only read `lineNumber`/`message` off returned errors, leaving the `line` field and `toString()` unexercised; this closes that gap.

**Tooling**

- **Publish audit: credit value-class constructors by field reads** ([audit.py](scripts/modules/audit.py)) — the "untested public methods" check matched the constructor's name token in `test/`, so a result/data class only ever built inside library code and returned (e.g. `CsvRowError`, produced by `parseCsv`) was flagged untested even when every field was asserted off the returned instance. The check now credits a constructor as covered when all its declared `final` instance fields are referenced in tests, and still flags the real gap when a field is never read. Internal tooling only — not shipped to package consumers.


---

## [1.4.0]

Eleven more utilities from the Roadmap-to-700 set — INI/.env config parsing, RFC 5545 recurrence (parse + expand), a holiday-aware business-day calendar and SLA clock, ISO 8601 interval parsing, an interval-overlap tree, a dependency resolver, a priority task scheduler, a token-bucket rate limiter, and a resource pool — plus the capabilities catalog rebuilt from the Dart AST so every public symbol is listed.
[log](https://saropa.com/developers/saropa-dart-utils/changelog/1.x/#v1-4-0)

### Added

- **`parseIni` / `parseEnv`** ([ini_parser_utils.dart](lib/parsing/ini_parser_utils.dart)) — read the two near-universal flat-config formats with no dependency. `parseIni` returns `section → key → value` (pre-header entries under the `''` global section, declared-empty sections preserved); `parseEnv` returns a flat `key → value` map for dotenv files and strips the `export ` prefix. The first `=` is the separator (so `url=http://host:80` keeps its colon), `#`/`;` full-line comments and blanks are skipped, surrounding quotes are stripped (double-quoted values expand `\n \t \r \\ \"`, single-quoted are literal), and `#` stays literal in values (no inline-comment stripping) so passwords/URLs/hex colors survive. A non-comment, non-section line lacking `=` throws `FormatException` — strict so config typos surface. Roadmap #626.
- **`parseRrule` + `RecurrenceRule` / `RecurFrequency` / `RecurWeekday`** ([rrule_parse_utils.dart](lib/datetime/rrule_parse_utils.dart)) — parse a practical subset of the RFC 5545 recurrence rule used by iCalendar / Google Calendar exports (`FREQ=WEEKLY;INTERVAL=2;BYDAY=MO,WE,FR;COUNT=10`) into an immutable, value-equal `RecurrenceRule`. Supports `FREQ` (DAILY/WEEKLY/MONTHLY/YEARLY), `INTERVAL`, `COUNT`, `UNTIL` (`yyyyMMdd[THHmmss][Z]`, UTC vs floating), `BYDAY`, `BYMONTHDAY` (1..31 / -1..-31), `BYMONTH`, and `WKST`; an optional `RRULE:` prefix is tolerated. Part order is irrelevant and duplicates take the last value. Unsupported parts (e.g. `BYSETPOS`, `BYHOUR`) throw `FormatException` rather than being silently dropped, so the subset boundary is explicit. `RecurWeekday` carries its `DateTime.weekday` number for the companion iterator. Roadmap #591.
- **`expandRecurrence`** ([recurrence_iterator_utils.dart](lib/datetime/recurrence_iterator_utils.dart)) — the companion to `parseRrule`: lazily generate the concrete occurrences of a `RecurrenceRule` from a start instant, in ascending order. A `sync*` generator, so an unbounded rule is safe — bound it with the rule's `count`/`until`, the `limit` argument, or `.take(n)`. Walks one FREQ×INTERVAL period at a time and expands the BY rules within it: WEEKLY BYDAY positioned relative to WKST, MONTHLY/YEARLY BYMONTHDAY (negative = from month-end) with non-existent days (e.g. day-31 in a 30-day month, Feb-29 off leap years) dropped, BYMONTH filtering. The start supplies each occurrence's time-of-day and UTC-ness and acts as DTSTART (earlier candidates skipped); date math uses calendar fields, not `Duration`, so it never drifts across DST. Roadmap #592.
- **`BusinessCalendar`** ([business_calendar_utils.dart](lib/datetime/business_calendar_utils.dart)) — a holiday-aware, weekend-configurable working-day calendar, extending the weekend-only free functions in `date_time_business_days_utils.dart`. Construct with a holiday list (matched by calendar day, time/zone ignored) and an optional custom weekend set (`{DateTime.friday, DateTime.saturday}` for regions that rest Fri/Sat); reuse it for `isBusinessDay` / `isWeekend` / `isHoliday`, `nextBusinessDay` / `previousBusinessDay`, `addBusinessDays` (skips weekends + holidays, negative goes backward), `businessDaysBetween` (count, `[start, end)`), and `businessDaysIn` (the list). Immutable after construction; calendar-field date stepping avoids DST drift. Roadmap #593.
- **`TaskScheduler`** ([task_scheduler_utils.dart](lib/async/task_scheduler_utils.dart)) — runs async tasks under a fixed concurrency cap, dispatching the highest-priority waiter whenever a slot frees (FIFO among equal priorities). The piece the FIFO `AsyncSemaphoreUtils` can't offer: a semaphore admits waiters in arrival order, whereas this reorders the backlog by importance so an urgent task jumps ahead of queued background work (without preempting jobs already running). `schedule(task, {priority})` returns a future for the task's result; a failed task never stalls the scheduler (the slot is always released). Exposes `running` / `pending` for monitoring; a sub-1 `concurrency` is rejected. Roadmap #655.
- **`TokenBucketRateLimiter`** ([rate_limiter_utils.dart](lib/async/rate_limiter_utils.dart)) — smooths bursts to a sustainable average rate: tokens refill continuously at `tokensPerSecond` up to a `capacity` (the burst ceiling, starts full), and work spends them. `tryAcquire([tokens])` is the non-blocking allow/deny primitive (no partial spend); `timeUntilAvailable([tokens])` reports the wait until a denied request would succeed, so the caller chooses to drop, queue, or delay; `availableTokens()` exposes the current fractional count. Time is read through an injectable `now` closure (defaults to `DateTime.now`), so refill is fully deterministic under test with no `Timer` or wall-clock coupling; a backward clock step accrues nothing. Requesting more than `capacity` (or fewer than 1) throws `ArgumentError`. Roadmap #670.
- **`ResourcePool<T>`** ([resource_pool_utils.dart](lib/async/resource_pool_utils.dart)) — a bounded, reusing pool for expensive-to-create resources (DB connections, HTTP clients, isolates). Grows lazily up to `maxSize`, reuses idle resources, and when all are busy makes further borrowers wait FIFO until a `release`. `use(action)` is the leak-proof entry point (acquire → run → release, even on throw); lower-level `acquire` / `release` are also exposed, plus `idleCount` / `inUseCount` / `waitingCount`. A failed `create` rolls back the slot so a transient factory error doesn't permanently shrink the pool. `close()` disposes idle resources via the optional `onDispose`, fails waiting borrowers with `StateError`, and blocks new acquisitions; resources still checked out at close are the caller's to dispose. Roadmap #666.
- **`parseIsoInterval`** ([iso_interval_parse_utils.dart](lib/datetime/iso_interval_parse_utils.dart)) — parse an ISO 8601 time interval into a `DateTimeRange`, supporting all three forms: `start/end`, `start/duration`, and `duration/end` (separated by `/`). Timestamps use Dart's native ISO parsing; the duration half is an ISO 8601 duration (`P[nY][nM][nW][nD][T[nH][nM][nS]]`, weeks folded into days, fractional time components allowed) applied with calendar arithmetic so years/months add as calendar units (Jan 31 + P1M normalizes correctly) and time-of-day + UTC-ness are preserved. A missing separator, a malformed half, two durations, or an inverted (`start` after `end`) interval throws `FormatException`. Roadmap #646.
- **`IntervalTree<T>` + `IntervalEntry<T>`** ([interval_tree_utils.dart](lib/collections/interval_tree_utils.dart)) — an overlap (stabbing) query index over inclusive `[low, high]` intervals: `queryPoint(x)` returns every interval containing a point, `queryRange(lo, hi)` every interval overlapping a range, and `hasOverlap(lo, hi)` short-circuits on the first hit — all `O(log n + k)` instead of an `O(n)` scan. Built once from a fixed set, balanced by median split and augmented with each subtree's max-`high` so branches prune. Distinct from `IntervalSchedulingUtils` (max non-overlapping subset) and `weightedIntervals` (DP optimizer): this is the lookup for calendar conflicts, IP-range matching, gap detection. Results come back in ascending `low` order. Roadmap #494.
- **`resolveDependencies` + `PackageManifest` / `DependencyResolution`** ([dependency_resolver_utils.dart](lib/collections/dependency_resolver_utils.dart)) — resolve a set of root requirements against a universe of available package versions (each with its own dependency constraints), picking one concrete version per package and returning a topological install order (dependencies first). Constraint matching supports `*`/`any`, caret (`^1.2.0`, including 0.x minor-lock semantics), the comparison operators `>= <= > < == =`, bare exact versions, and space-separated compound constraints (AND). Reuses `compareVersions` for ordering and `topologicalSort` for the install order + cycle detection; throws `DependencyResolutionException` on an unknown package, an unsatisfiable constraint set, or a cycle. Greedy highest-version over a fixpoint worklist (terminating, no backtracking — documented as simple-lock-file scope, not a SAT solver). Roadmap #540.
- **`SlaCalculator` + `BusinessHours` / `OpenWindow`** ([sla_calculator_utils.dart](lib/datetime/sla_calculator_utils.dart)) — compute SLA deadlines and elapsed working time against a weekly open-hours schedule, optionally skipping holidays via a `BusinessCalendar` (#593). `BusinessHours` holds open windows per weekday (`OpenWindow(startMinute, endMinute)`, half-open) with a `uniform` factory for the common "9-to-5 on weekdays" case. `addWorkingTime(start, amount)` returns the instant N working hours later (rolling across close boundaries, weekends, and holidays; clamps a before-open start to open); `workingTimeBetween(start, end)` sums open-hour time in a span; `isOpen(at)` tests a single instant. Calendar-field stepping avoids DST drift; a fully-closed schedule throws `StateError` rather than looping. Roadmap #595.
- **`QuietHours` + `QuietWindow`** ([quiet_hours_utils.dart](lib/datetime/quiet_hours_utils.dart)) — "do not disturb" time-of-day blackout windows for deferring notifications. `QuietWindow(startMinute, endMinute)` is a daily minute-of-day window that may wrap past midnight (start > end, e.g. `1320`→`420` = 22:00–07:00). `isQuiet(at)` tests membership; `quietUntil(at)` returns the instant quiet ends when `at` is muted (else null), chaining back-to-back/overlapping windows into one contiguous stretch — so a held notification can be scheduled for exactly when quiet lifts. A `daily` factory covers the single-window case. Simpler than `BusinessHours` (a per-weekday OPEN schedule); quiet windows apply every day. Roadmap #613.
- **`BoundedWorkQueue<T>`** ([bounded_work_queue_utils.dart](lib/async/bounded_work_queue_utils.dart)) — a fixed-capacity async producer/consumer channel with backpressure: `push(item)` returns a future that stays pending while the buffer is full (throttling a fast producer to the consumer's pace) and `pull()` waits while empty. Hand-off is FIFO and direct (a waiting consumer receives a pushed item without it touching the buffer). Non-blocking `tryPush` (false when full) / `tryPull` (null when empty) variants, plus `length` / `isFull` / `pendingProducers` / `pendingConsumers`. `close()` blocks new pushes, fails blocked producers/consumers, and lets consumers drain already-buffered items before erroring. Complements `TaskScheduler` (which is for fire-and-forget concurrency, not flow control). Roadmap #654.
- **`SlidingWindowRateLimiter`** ([sliding_window_rate_limiter_utils.dart](lib/async/sliding_window_rate_limiter_utils.dart)) — enforces "no more than `limit` events in any trailing `window`" exactly, by keeping recent event timestamps and counting those still inside the window. The precise counterpart to the token bucket (#670): the bucket smooths to an average rate with O(1) memory and allows bursts to its capacity, this gives an exact rolling-window count with O(limit) memory and no over-limit burst. `tryAcquire()` records-and-allows or denies; `currentCount()` and `timeUntilAvailable()` (when the oldest event ages out) round it out. Time is read through an injectable `now` closure for deterministic tests; the window's lower bound is exclusive (an event exactly `window` old has expired). Roadmap #685.
- **`ReadWriteLock`** ([read_write_lock_utils.dart](lib/async/read_write_lock_utils.dart)) — an async reader/writer lock: many `read(action)` scopes run concurrently OR one `write(action)` runs exclusively, never both — the right primitive for a read-heavy cache where `AsyncMutexUtils` would needlessly serialize reads. Writer-preference by default (a waiting writer blocks newly-arriving readers, so a stream of reads can't starve a write); `writerPreferred: false` switches to reader-preference for max read throughput. Both scopes release on throw and expose `activeReaders` / `isWriteLocked` / `waitingReaders` / `waitingWriters`. Roadmap #653.
- **`MultiIndexCollection<T>`** ([multi_index_collection_utils.dart](lib/collections/multi_index_collection_utils.dart)) — an in-memory table maintaining several secondary hash indexes at once, so the same items can be looked up by different keys in O(1) instead of scanning (a user list queried by id, by email, AND by city). Construct with named key extractors; `add`/`addAll`/`remove` keep every index in sync (empty buckets pruned). `getBy(index, key)` returns the matching list (non-unique by default), `getOneBy` the first match (unique-index convenience), `containsKey` tests presence; `all` / `length` / `indexNames` expose the contents. Distinct from `buildInvertedIndex` (text search) and the row/column transposers. Roadmap #505.
- **`evaluateExpression` / `evaluateBool`** ([expression_evaluator_utils.dart](lib/parsing/expression_evaluator_utils.dart)) — evaluate a string expression over a supplied variable map with NO host access (no function calls, no property access, no `eval`), so untrusted formula input (a rule, computed column, feature-flag condition) runs without executing arbitrary code. Supports numbers, `'string'`/`"string"` literals, `true`/`false`, named variables, arithmetic (`+ - * / %`, unary `-`), comparison (`== != < <= > >=`), boolean (`&& || !`), and parentheses, with correct precedence. Lexing reuses the `tokenize` pipeline (#434). Any syntax error, unknown variable, or type mismatch throws `FormatException`; `evaluateBool` is the convenience that requires a boolean result. Roadmap #634.
- **`filterRows` / `compileFilter` + `RowPredicate`** ([sql_filter_utils.dart](lib/parsing/sql_filter_utils.dart)) — filter a list of `Map<String, Object?>` rows with a SQL `WHERE`-style clause (`age > 18 AND city LIKE 'New%'`) instead of a hand-written closure. `compileFilter` parses the clause once into a reusable `RowPredicate`; `filterRows` applies it. Grammar: `AND`/`OR`/`NOT`/parentheses, comparisons `= <> != < <= > >=`, `LIKE` (`%` any run, `_` one char, case-sensitive), `IN (…)`, `IS [NOT] NULL`, and literals (number, `'string'`, `true`, `false`, `null`); keywords are case-insensitive. Ordering across incomparable types yields no match (SQL's unknown→false). Record-oriented and SQL-flavored, distinct from the scalar `evaluateExpression` (#634); both reuse the `tokenize` lexer. Roadmap #633.
- **`expandUriTemplate`** ([url_template_utils.dart](lib/url/url_template_utils.dart)) — expand RFC 6570 URI templates against a variable map, the way an API client builds a request URL from `/users/{id}{?fields*}`. Covers Levels 1–3 plus the prefix (`{var:3}`) and explode (`{list*}`) modifiers: simple `{var}` and multiple `{a,b}`, reserved `{+var}` / fragment `{#var}` (keep reserved chars), and the `. / ; ? &` operators with their separators and `name=` formatting for the named ones. Values may be string/number/bool/`List`; an undefined variable contributes nothing; percent-encoding is UTF-8 and RFC 3986-correct. Complements `UriPattern` (#630, which matches paths) — this builds them. Roadmap #629.
- **`LogLineParser`** ([log_line_parser_utils.dart](lib/parsing/log_line_parser_utils.dart)) — parse log lines against a format template with `{field}` placeholders, extracting each field into a `Map<String, String>`. Literal text between placeholders (spaces, brackets, quotes) delimits the fields, so the common access-log shapes parse without a bespoke regex. Presets `LogLineParser.apacheCommon()` / `apacheCombined()` / `nginxCombined()` cover the standard formats; a custom format is just a template string, and a field can carry an explicit regex (`{status:\d+}`) when the default lazy match would over-match. `parse(line)` returns the field map or null on a non-match; `fields` lists the names in order. Roadmap #631.

### Internal

**Changed**

- **Renamed the two private `_Node` helper classes to `_IntervalNode` ([interval_tree_utils.dart](lib/collections/interval_tree_utils.dart)) and `_TrieNode` ([trie_utils.dart](lib/collections/trie_utils.dart)) to clear the publish audit's duplicate-class-name flag (file-private, no public API change).**
- **Inline WHY-comments added to the parser/iterator internals flagged by the publish audit (no behavior change).** The recursive-descent levels of the expression evaluator (`_equality`/`_comparison`/`_additive`/`_multiplicative`/`_primary`/`_resolveIdentifier`) and SQL filter (`_comparison`/`_value`/`_keywordLiteral`/`_applyOrder`), the RRULE part dispatcher (`apply`), the recurrence candidate generators (`_candidatesFor`/`_dailyCandidates`), the interval-tree overlap prune (`_anyOverlap`), the quiet-hours latest-end scan (`_latestEndCovering`), the URI-template expander (`_expandExpression`), and the INI escape decoder (`_escapeChar`) now carry block-level comments explaining precedence climbing, the augmented-tree pruning rules, BY-filter gating, and the type-coercion/error-path decisions a cold reader couldn't infer from the identifiers alone.
- **`CAPABILITIES.md` rebuilt from the Dart AST so it lists EVERY public symbol + a release/date header (docs/tooling only, no API change).** Replaced the doc-comment-gated regex generator with `tool/gen_capabilities.dart`, which parses each file with `package:analyzer` and enumerates every public declaration — documented or not. This closes two gaps in the old output: undocumented public symbols were silently dropped (a container type like `DateConstants` never appeared, and getters such as `CircuitBreakerUtils.isClosed` were missing), and field initializers were mislabeled (`final Duration x = Duration(...)` showed up as a `Duration` constructor; function-typed fields as a `Function` constructor). Result: **1834 symbols across 383 files**, up from 1528/371, with correct kinds. The title now carries `**Release X.Y.Z** · Generated yyyy-mm-dd` (version read from `pubspec.yaml`), so each snapshot is identifiable. Added `analyzer` as a direct `dev_dependency` (already resolved transitively at `^11.0.0`, no new download) so the tool script can import it. `publish.py` step 4 now runs the Dart generator (`dart run tool/gen_capabilities.dart`).

**Fixed**

- **Quieted IDE-only stylistic-lint false positives in async/parsing utilities (no API or behavior change).** The analysis-server view of `saropa_lints` surfaces opt-in stylistic-tier rules that `flutter analyze` (recommended tier) does not enforce — several of which misfire on correct code: `prefer_reusing_assigned_local` on a recursive-descent parser's token-consuming `_and()`/`_equality()`/`_not()` calls (reusing the local would skip a parse), `avoid_string_concatenation_loop` on numeric `_asNum(...) + _asNum(...)`, and `prefer_correct_callback_field_name` / `prefer_correct_handler_name` on an injected `now` clock, an `indexers` map, a `start` thunk, and the `isClosed` state getter. Added targeted `// ignore: saropa_lints/<rule> -- reason` suppressions (the plain form is not honored for these rules) plus two trailing commas, and filed upstream false-positive reports for the two rules whose logic is still wrong in source (`prefer_reusing_assigned_local`, `prefer_correct_handler_name`). Affected: `bounded_work_queue_utils.dart`, `rate_limiter_utils.dart`, `read_write_lock_utils.dart`, `sliding_window_rate_limiter_utils.dart`, `task_scheduler_utils.dart`, `multi_index_collection_utils.dart`, `expression_evaluator_utils.dart`, `sql_filter_utils.dart`, `log_line_parser_utils.dart`, `url_template_utils.dart`, `business_calendar_utils.dart`, `sla_calculator_utils.dart`.
- **`CAPABILITIES.md` descriptions no longer truncate at inline periods (docs/tooling only).** `firstSentence` in [tool/gen_capabilities.dart](tool/gen_capabilities.dart) cut at the first `. `, so any description with an inline period lost everything after it (`Target false positive rate (e.g.` dropped the `0.01 for 1%` example; `Splits … (split on .` dropped `! ?`). It now ends the sentence only on a period that sits outside backticks and balanced parentheses, is followed by a space/end, and is not an abbreviation (`e.g.`, `i.e.`, `vs.`) or single-letter dot, so the example survives intact.
- **`CAPABILITIES.md` no longer leaks internal `roadmap #NNN` markers (docs/tooling only).** Internal backlog references in dartdoc (`Async barrier: wait for N events — roadmap #676.`) were emitted verbatim to the customer-facing catalog. `firstSentence` now strips them after the sentence cut, with no dangling period (164 leaked references → 0).
- **`CAPABILITIES.md` no longer promotes a member's dartdoc to the file purpose (docs/tooling only).** When a file had no library-level doc, `filePurpose` used the first member's `///` (e.g. a field doc on `html/html_entity_data.dart`) as the whole file's purpose. It now suppresses a leading block whose offset matches the first declaration's doc comment, so only a genuine library/floating note is used. Regression tests: [test/tool/gen_capabilities_test.dart](test/tool/gen_capabilities_test.dart).


---

## [1.3.0]

Ten new utilities from the Roadmap-to-700 set: a forgiving JSON-to-model reader, a CSV writer, a path-template matcher, stream zip/combine operators, multi-key grouping, a swappable cache interface with a write-through loader, date-format presets, ICU plural/select message lite, timing wrappers, and a JSON pretty-printer.
[log](https://saropa.com/developers/saropa-dart-utils/changelog/1.x/#v1-3-0)

### Added

- **`JsonModelReader`** ([json_model_mapper_utils.dart](lib/parsing/json_model_mapper_utils.dart)) — reads typed fields (`requireString`/`requireInt`/`requireBool`/`requireDouble`/`requireList`/`optionalString`/`child`) from decoded JSON, accumulating a `ValidationErrors` list instead of throwing on the first bad field. Distinguishes missing (`code: 'missing'`) from wrong-type (`code: 'type'`), widens `int`→`double`, and reports nested failures with dotted paths (`address.city`) on a shared collection. Roadmap #637.
- **`writeCsvLine` / `writeCsv`** ([csv_writer_utils.dart](lib/parsing/csv_writer_utils.dart)) — the inverse of `parseCsvLine`: encode rows to CSV with RFC 4180 auto-quoting (a field is quoted only when it contains the delimiter, a quote, CR, or LF; embedded quotes are doubled). Configurable `delimiter` (TSV via `\t`), `eol` (CRLF default), and `forceQuote`. Round-trips with `parseCsvLine`. Roadmap #622.
- **`UriPattern`** ([uri_pattern_utils.dart](lib/url/uri_pattern_utils.dart)) — compile a path template (`/users/{id}/posts/{slug}`) and `match()` concrete paths to extract named segment params, or null on no match. Supports a typed `{id:int}` constraint (matches only integer segments) and ignores leading/trailing slashes. Segment-based, no regex. Roadmap #630.
- **`zipStreams` / `combineLatestStreams`** ([stream_combine_utils.dart](lib/async/stream_combine_utils.dart)) — `zipStreams` pairs two streams by index (lock-step, drops the unpaired tail); `combineLatestStreams` emits the combination of the latest values whenever either source emits, once both have produced a value. Both forward errors, complete when their sources do, and cancel sources on cancel. `combineLatest` subscribes lazily on listen. Roadmap #661.
- **`groupByKeys` / `aggregateByKeys` / `MultiKey`** ([multi_key_group_utils.dart](lib/collections/multi_key_group_utils.dart)) — group an iterable by several key selectors at once into value-equal `MultiKey` buckets (a raw `List` can't be a map key), then optionally reduce each bucket with an aggregator (count/sum/avg per `(country, year)`). Preserves first-seen order. Roadmap #477.
- **`Cache<K, V>` interface + `WriteThroughCache`** ([cache_interface.dart](lib/caching/cache_interface.dart)) — a common `get`/`set`/`clear` contract now implemented by `LruCache`, `TtlCache`, and `SizeLimitCache`, so call sites can depend on "a cache" and swap the eviction policy freely. `WriteThroughCache` wraps any `Cache` with an async loader: a miss loads once and stores (read-through), concurrent misses for the same key share one in-flight load (thundering-herd guard), and a failed load is not cached so the next call retries. Roadmap #523.
- **`formatDateShort` / `formatDateMedium` / `formatDateLong` + `DateFormatNames`** ([date_format_preset_utils.dart](lib/datetime/date_format_preset_utils.dart)) — dashboard date presets without the `intl` dependency: short is ISO `2026-06-10` (locale-independent, sorts lexically), medium is `Jun 10, 2026`, long is `Wednesday, June 10, 2026`. Month/weekday names are injected via `DateFormatNames` (English default) so the presets render in any language while the layout stays fixed. Roadmap #615.
- **`icuPlural` / `icuSelect`** ([icu_message_utils.dart](lib/string/icu_message_utils.dart)) — ICU MessageFormat lite: `icuPlural(count, {zero, one, other})` picks a plural form (English cardinal rules) and substitutes `#` with the count; `icuSelect(value, cases, {other})` picks a gendered/category form. No parser, no `intl`. Unlike `String.pluralize` (appends an `s`), these choose among caller-supplied, locale-routable forms. Roadmap #414.
- **`observeAsync` / `observeSync`** ([observability_utils.dart](lib/async/observability_utils.dart)) — wrap an operation to measure its wall-clock duration and report the outcome through optional `onSuccess(elapsed, result)` / `onError(elapsed, error, stackTrace)` hooks (logging, metrics, tracing), returning the result unchanged or rethrowing the original error. Transparent: timing only, never swallows a failure. Roadmap #680.
- **`prettyPrintJson`** ([json_pretty_print_utils.dart](lib/parsing/json_pretty_print_utils.dart)) — render decoded JSON as an indented string with a configurable `indent` width (`0` for compact single-line) and optional recursive `sortKeys` (via `canonicalizeJson`) for stable, diff-friendly output. Roadmap #436.
- **`tokenize` + `TokenRule` / `Token`** ([tokenizer_pipeline_utils.dart](lib/string/tokenizer_pipeline_utils.dart)) — a reusable lexer core: walk input taking the first ordered `TokenRule` that matches as a prefix, emitting `Token(type, value, start)` or skipping (`shouldSkip` rules like whitespace/comments). Rule order resolves ambiguity deterministically; an unmatched position throws `FormatException` with the offset; zero-width matches are rejected so the cursor always advances. Roadmap #434.
- **`diffSequences` / `diffWords` / `diffSentences` + `SeqDiffOp` / `SeqDiffKind`** ([text_diff_structured_utils.dart](lib/string/text_diff_structured_utils.dart)) — LCS-based structured diff returning an ordered `equal`/`insert`/`delete` edit script (not a rendered string) so a UI can color or animate changes. `diffWords`/`diffSentences` reuse the existing `tokenizeWords`/`tokenizeSentences` splitters; the generic `diffSequences<T>` engine works on any list. Roadmap #415.
- **`empiricalCdf` / `cdfAt` / `cumulativeHistogram` + `CdfPoint`** ([cdf_utils.dart](lib/stats/cdf_utils.dart)) — the cumulative view of numeric samples: `empiricalCdf` returns one `CdfPoint(value, p)` per distinct value (p = fraction ≤ value), `cdfAt` evaluates the CDF at a point, and `cumulativeHistogram` is the running total of the existing `histogramFixed`. Complements the bin-counting histogram utils. Roadmap #574.
- **`validateJsonSchema` + `FieldSchema` / `JsonType`** ([json_schema_utils.dart](lib/parsing/json_schema_utils.dart)) — declare a JSON object as a `field → FieldSchema` map and validate it in one pass, collecting a `ValidationErrors` list: required presence (`missing`), type match (`type`), and `allowed`-set/enum membership (`enum`). A non-map input yields a single object-level type error. Companion to `JsonModelReader`. Roadmap #636.
- **`groupedStats` + `NumericStats`** ([grouped_stats_utils.dart](lib/stats/grouped_stats_utils.dart)) — group an iterable by a key and compute the common numeric bundle (count, sum, min, max, mean) per group in a single pass, no custom reducer. Every returned group has `count ≥ 1` (no divide-by-zero in `mean`). The "totals and averages per category" report in one call. Roadmap #571.

### Internal

**Changed**

- **Lint cleanup across `lib/` (no API or behavior change).** Resolved 68 of the live saropa_lints violations a full insanity-tier scan surfaced: added explicit type arguments to 46 empty collection literals (`<int>[]`, `<Map<String, Object?>>[]`, etc.) so they match the codebase's double-explicit convention; reused an already-assigned local in `deepMerge` instead of re-reading `MapEntry.value`; and extended the existing documented `// ignore` directives on the diagnostic `debugPrint` sites in `JsonUtils`, `Base64Utils`, and `async_more_utils` to also cover the sibling `avoid_debug_print` / `avoid_stack_trace_in_production` rules. Reworded two prose design-notes so they no longer trip `prefer_no_commented_out_code`, and suppressed the Flutter-app-lifecycle rules (`avoid_work_in_paused_state`, `require_workmanager_for_background`) on `HeartbeatUtils` with a reason, since they do not apply to a pure-Dart timer primitive. The remaining `prefer_list_first` hits are string-index false positives (`String` has no `.first`) and were left unchanged.
- **Publish-audit accuracy + coverage (no API or behavior change).** Rebuilt the `scripts/modules/audit.py` declaration matcher and test-discovery so the publish audit stops reporting false positives: doc-header findings 94→0, recursion findings 29→0 (the check was removed — every hit was legitimate recursion), and per-method "0 tests" false positives eliminated via a global tested-identifier scan (methods tested in combined files like `duration_format_parse_test.dart` are now credited). Wrote tests for the 29 genuinely-untested public methods (new `*_untested_test.dart` / feature test files under `test/`). Added explanatory WHY-comments to 61 of 92 under-commented function bodies across `lib/` (algorithm intent: k-way merge, A\*, Dijkstra, Floyd–Warshall, knapsack, LIS, Rabin-Karp, kmeans, trial-division primes, LCS, bin-packing, inverted index, and more); 31 remain as tracked documentation debt.
- **Closed the remaining 31 under-commented bodies + fixed the last audit warning (no API or behavior change).** Added WHY-comments to the final 31 function bodies the audit still flagged (`prefixFrequencyTable`, `maxWeightIntervals`, `rank`, `addBusinessDays`, `_buildDurationParts`, `roundMinutes`, `lowestCommonAncestor`, `diff`, `takeEveryNth`/`skipEveryNth`, `allEqual`, `renameKeys`, `upsert`, `getNested`, `abbreviateName`, `decodeVarint`, `linearRegression`, `simpleMovingAverage`, `outlierIndicesByMAD`, `stratifiedSampleIndices`, `didYouMean`, `stripSubstring`, `wrapAtChars`, `allIndicesOf`, `textFingerprint`, `cosineSimilarity`, `tokenizeSentences`, `pathRelative`, `validateOneOfRequired`, `parseIpv4`, `jwtPayload`) — documenting the invariants and failure modes the names alone can't carry (window-sort precondition, MAD-zero divide guard, varint overflow bail-out, base64url padding restore, and so on), with the big-O prose phrased to avoid `prefer_no_commented_out_code` false positives. Corrected the lone live analyzer warning by prefixing the `WriteThroughCache` suppression with the plugin namespace (`// ignore: saropa_lints/require_cache_expiration`) so it is actually honored — expiration is delegated to the wrapped `Cache`. `dart analyze` is now clean across `lib/`.


---

## [1.2.0] - 2026-06-10

A handful of everyday helpers: skip nulls while mapping, a readable `none()` check, sum or average by a selector, middle-eliding for long strings and paths, and float comparison that shrugs off rounding error. The published download is slimmer, too.
[log](https://saropa.com/developers/saropa-dart-utils/changelog/1.x/#v1-2-0)

### Added

- **`Iterable.none(predicate)`** ([iterable_none_extensions.dart](lib/iterable/iterable_none_extensions.dart)) — the boolean complement of `any`; returns `true` when no element matches (and `true` for an empty iterable, matching `every`). Reads as intent and removes the easy-to-misplace `!any(...)`.
- **`Iterable.mapNotNull(selector)` / `Iterable<T?>.whereNotNull()`** ([iterable_map_not_null_extensions.dart](lib/iterable/iterable_map_not_null_extensions.dart)) — map-and-drop-nulls in a single lazy pass, recovering the non-nullable result type without a separate `whereType`/`cast`.
- **`Iterable.sumBy(selector)` / `Iterable.averageBy(selector)`** ([iterable_sum_by_extensions.dart](lib/iterable/iterable_sum_by_extensions.dart)) — numeric sum/mean over a selector, so reductions work on any element type. `sumBy` returns `0` for empty; `averageBy` returns `null` for empty (no silent `NaN`).
- **`String.truncateMiddle(maxLength, {ellipsis})`** ([string_truncate_middle_extensions.dart](lib/string/string_truncate_middle_extensions.dart)) — elides the middle while keeping both ends visible (paths, hashes, IDs). Grapheme-cluster safe, so emoji are never split; degrades to a leading cut when the budget is too small.
- **`double.isCloseTo(other, {relativeTolerance, absoluteTolerance})`** ([double_close_to_extensions.dart](lib/double/double_close_to_extensions.dart)) — tolerance-based float comparison (`(0.1 + 0.2).isCloseTo(0.3)` is `true`). Combines an absolute floor (meaningful near zero) with a relative tolerance (scales to large magnitudes); `NaN` is never close, same-sign infinities are.
- **`nthSmallest` / `nthLargest`** ([quickselect_utils.dart](lib/collections/quickselect_utils.dart)) — k-th order statistic via quickselect (median-of-three pivot), O(n) average without a full sort; returns `null` for an out-of-range k and never mutates the input.
- **`Iterable.stableSortBy` / `stableSort`** ([iterable_stable_sort_extensions.dart](lib/iterable/iterable_stable_sort_extensions.dart)) — stable sort that preserves the input order of equal elements, unlike Dart's `List.sort` (which is not guaranteed stable) — needed for correct multi-pass sorting.
- **`longestCommonSubsequence` / `longestCommonSubsequenceLength`** ([lcs_sequence_utils.dart](lib/collections/lcs_sequence_utils.dart)) — LCS of two lists (order-preserving, gaps allowed), distinct from the existing contiguous LCS-substring; the length variant uses O(min) space.
- **`deepFreeze`** ([deep_freeze_utils.dart](lib/map/deep_freeze_utils.dart)) — recursively unmodifiable copy of a map/list/set tree; any mutation at any depth throws `UnsupportedError`. A copy, so later edits to the original do not show through.
- **`getByJsonPath`** ([json_path_utils.dart](lib/parsing/json_path_utils.dart)) — read a value from decoded JSON by a simple `$.a.b[0]` path; returns `null` for any missing/out-of-range segment. Deliberately not full JSONPath (no wildcards/filters/recursive descent).
- **`CronSchedule.tryParse` + `nextRunAfter`** ([cron_utils.dart](lib/parsing/cron_utils.dart)) — parse a 5-field cron expression (`*`, lists, ranges, steps) and compute the next run after a given time, with Vixie-cron OR semantics for the two day fields; returns `null` for malformed expressions and for impossible schedules (no match within four years).
- **`parseAcceptLanguage`** ([accept_language_utils.dart](lib/parsing/accept_language_utils.dart)) — parse an `Accept-Language` header into `LanguageRange`s ordered by quality (stable on ties); drops `q=0`, skips malformed entries.
- **`parseRangeHeader`** ([range_header_utils.dart](lib/parsing/range_header_utils.dart)) — parse an HTTP `Range` header (`bytes=` unit) into `ByteRange`s, supporting explicit, open-ended, suffix, and multi-range forms; `null` on unsupported unit or any malformed range.
- **`canonicalizeUrl`** ([url_canonicalize_utils.dart](lib/url/url_canonicalize_utils.dart)) — canonical URL form for dedupe/cache keys: lower-cased scheme/host, default port dropped, query parameters (and repeated values) sorted, optional fragment removal.
- **`debounceStream`** ([stream_debounce_utils.dart](lib/async/stream_debounce_utils.dart)) — re-emits stream values only after a quiet gap (latest-wins per burst); flushes the trailing pending value on close and forwards errors immediately.

- **`CAPABILITIES.md` — a complete per-symbol index of every public utility** (1,391 symbols across 352 files), grouped by category with one-line descriptions and per-file import paths, for teams evaluating or adopting the library. Covers every documented public member — methods, getters, functions, constructors, **fields, enum values, setters**, typedefs, classes, and extensions (verified: zero undocumented public members repo-wide). Generated by `tool/gen_capabilities.py` from the documented public API; linked from the README's "What's Included" section.

### Fixed

- **First 1.2.0 publish attempt was rejected by pub.dev validation (exit 65), so the tag/release existed but pub.dev served nothing.** Two artifacts — `.favorites.json` (VS Code Favorites extension state) and `coverage/lcov.info` (generated by `flutter test --coverage`) — were tracked in git while also matching `.gitignore` rules. `dart pub publish --dry-run` emits a warning for "checked-in files ignored by a `.gitignore`" and exits 65, which the publish workflow treats as a hard failure (the `.pubignore` tarball trim does not clear this warning — it is about git tracking state, not package contents). Both files are now untracked (kept on disk); the dry run passes and 1.2.0 reached pub.dev. No `lib/` changes.
- **16 implemented utilities were unreachable via the barrel import.** Extensions and helpers that only had direct file imports — `cartesian`, `diff`, `firstWhereOrElse`, `flattenDeep`, `groupByTransform`, `mapIndexed`, `minBy`/`maxBy`, `consecutivePairs` (and the rest of `iterable_more`), `allPairs`, `sortByThenBy`, `splitAt`, `symmetricDifference`, `shuffleWithSeed`, `topK`, `race`/`allSettled`/`retryTimes`, and `GestureUtils` — are now exported from `package:saropa_dart_utils/saropa_dart_utils.dart`, honoring the README's "one import" promise. A new `test/barrel_exports_test.dart` imports only the barrel and exercises each, so the reachability (and absence of any method-name ambiguity) is regression-guarded. The internal `html_entity_data.dart` data table stays unexported by design.

### Internal

**Changed**

- **Publish audit (`scripts/modules/audit.py`) rebuilt for accuracy — ~600 noisy findings reduced to ~220 genuine ones.** The audit's findings were dominated by artifacts of its regex declaration matcher and test-file mapping, not real defects. Changes:
  - **Declaration matcher replaced** with a balanced-delimiter parser. The old regex both MISSED real generic functions (`Future<T> raceFirst<T>(... Function() ...)` never matched, so it was invisible to every check) and mis-captured type names from generic bounds / constructor calls / string literals (`nWayMerge<T extends Comparable<…>>(` was reported as `Comparable`; `= Completer<T>()` as `Completer`; `'TrieUtils()'` inside a string as `TrieUtils`). The parser finds the real name (the identifier before the parameter `(`, after an optional balanced `<…>`), strips string literals, and rejects names in expression/call/list-element position by the preceding character and the post-`)` tail.
  - **Test discovery made global.** The per-parameter check mapped each lib file to a single `<name>_test.dart`, but this repo groups several lib files under one combined test (e.g. `duration_format_utils.dart` → `duration_format_parse_test.dart`), so well-tested methods reported 0 tests. It now counts references across all of `test/`. Also fixed a `break` that credited only the first member per test block, zeroing the rest.
  - **Per-parameter check redefined** to "untested public methods (with parameters)". Per-parameter-variation coverage is unmeasurable by name matching, so the old "N+1 test blocks" floor was an arbitrary proxy; the measurable, meaningful signal is whether a method is referenced by ANY test.
  - **Non-public declarations skipped** for doc/test/param checks (private members, `ClassName._()` constructors, members of private types like `class _Node`); **nested local closures** excluded via a containment filter; **`@override`** members excluded from the doc check (they inherit docs); the **doc-walk** now skips multi-line signature continuations.
  - **"Possible recursion" check removed** — every hit was legitimate recursion (tries, graph traversal, deep transforms) and a regex cannot do base-case analysis; the genuine empty-catch smell is kept.
  - **Inline-comment density** no longer counts plain `final`/`var` declarations (policy: "well-named identifiers cover WHAT; comment WHY on branches/loops").
  - Net on this repo: missing-doc-headers 94→1 (the 1 is a local closure under a multi-line signature), recursion 29→0, untested-public-methods now 29 (all verified genuinely untested), sparse-comments 190 (genuine inline-comment debt). The remaining findings are real, not noise.
- **`publish.py` now regenerates `CAPABILITIES.md` automatically during release** (step 4, after the remote-sync check and before formatting), so the per-symbol index can never ship stale — the release commit stages it via `git add -A`. Non-fatal if the generator errors.
- **`ROADMAP_TO_400.md` reached 400/400 and was archived to `plans/history/2026.06/2026.06.10/`.** All originally-outstanding items are implemented; `ROADMAP_TO_700.md` remains the active forward roadmap.
- **README now carries a quality-standard banner** stating the bar every utility meets — world-class lint-clean code, detailed dartdoc on every public member, and comprehensive unit-test coverage.
- **Hardened today's new utilities to that bar.** Documented the `LanguageRange` and `ByteRange` constructors, resolved trailing-comma lints in `deep_freeze_utils.dart`, and reworded two comments that tripped the commented-out-code heuristic. All 15 new files pass `dart analyze` (including `saropa_lints` and `public_member_api_docs`) with zero issues.
- **Trimmed the published pub.dev tarball via `.pubignore`.** Repo-internal directories that no consumer needs — `test/`, `plans/` (130 files), `tool/`, `bugs/`, `reports/`, `scripts/`, and the `coverage/` artifact — are now excluded from the package. `lib/`, `example/`, `assets/`, and the standard README/CHANGELOG/LICENSE/pubspec files remain. Takes effect on the next release; does not alter the already-published 1.1.6.
- **Every release in `CHANGELOG.md` and `CHANGELOG_HISTORY.md` now carries a plain-language opening line followed immediately by a `[log]` link to that version's changelog** (`https://saropa.com/developers/saropa-dart-utils/changelog/N.x/#vX-Y-Z`; `[Unreleased]` has no version anchor). The maintenance-note template URL was corrected from the `saropa-log-capture` repo to `saropa_dart_utils`.
- **`publish.py` (v2.8) now enforces the release-intro/log-link convention before publishing.** A new pre-check requires the release section to open with a plain-language intro line and pins its `[log]` link to the proposed version's tag (rewriting the `[Unreleased]` template's `main` reference to `vX.Y.Z` automatically). A missing intro prompts retry / ignore / abort, defaulting to retry so the operator can add it in an editor and re-check without restarting the run. New `version_changelog` helpers `has_release_intro` and `update_log_link` carry the logic.


---

## [1.1.6]

A republish fix: 1.1.5's exact content reaches pub.dev now that a missing test dependency is declared. No library changes.
[log](https://saropa.com/developers/saropa-dart-utils/changelog/1.x/#v1-1-6)

### Fixed

- **Release fix: `dart pub publish` failed validation (exit 65), so 1.1.5 never reached pub.dev.** `test/async/debounce_utils_test.dart` and `test/async/heartbeat_utils_test.dart` import `package:fake_async/fake_async.dart`, but `fake_async` was only available transitively (via `flutter_test`) and was not declared in `pubspec.yaml`. pub.dev rejects publishing a package whose sources import an undeclared library. Added `fake_async: ^1.3.3` to `dev_dependencies` (matching the version `flutter_test` resolves). No `lib/` changes — this republishes the 1.1.5 content under 1.1.6.

---

## [1.1.5]

We added a large batch of unit tests across the library and fixed the five correctness bugs they turned up — edit distance, value caching, an async barrier, CSV dialect detection, and search-query parsing.
[log](https://saropa.com/developers/saropa-dart-utils/changelog/1.x/#v1-1-5)

### Fixed

These five correctness bugs were surfaced by the new unit tests (see Maintenance → Tests) and are now fixed and covered by those tests:

- **`damerauLevenshteinDistance` scored an adjacent transposition as 2 instead of 1.** The rolling-row optimization read the transposition term from `prevRow[j-2]` (row `i-1`), but the OSA recurrence requires `d[i-2][j-2]` — two rolling rows are insufficient. Now uses three rolling rows; e.g. `'ca'→'ac'` and `'abc'→'acb'` correctly return 1.
- **`singleValueCache` re-ran its compute on every call when the result was `null`.** `cached ??= compute()` never stores `null`; replaced with an explicit `computed` flag so a `null`-returning compute runs exactly once, as documented. (`memoize1` was already correct via `putIfAbsent`.)
- **`AsyncBarrierUtils.signal()` threw `Bad state: Future already completed` when called more than `count` times.** Added an `isCompleted` guard so extra signals are a no-op.
- **`detectCsvDialect('')` (and any tab-free first line) returned a tab delimiter** instead of the documented comma, because the `tabs >= commas` tie-break picks tab on `0 >= 0`. Tab is now chosen only when tabs are actually present.
- **`SearchQueryParserUtils.parseSearchQuery` kept the leading `-` in a negated word's text when it preceded a quoted phrase.** The pre-phrase branch now strips `-` like the trailing-words branch; the negation is captured in `isNegated`.

### Internal

**Static analysis**

- **Resolved all 149 `dart analyze` INFO findings — the analyzer now reports 0 issues across `lib/` and `test/`.** Real improvements were made where they help the code: single-statement block bodies converted to arrow expressions; never-reassigned locals made `final`; double-quoted literals switched to single quotes; explicit null checks replaced with null-aware calls and `??`; consecutive same-target calls converted to cascades; a parameter reassignment replaced with a local; commented-out code removed; a curly apostrophe corrected to a straight one in dartdoc; one-shot `addAll` of a literal converted to a spread. False positives were documented rather than worked around destructively: an `addAll` accumulating across a loop is kept (a spread rebuild each pass would be O(n²)); `Error.throwWithStackTrace` returns `Never`, so its flagged "ignored return value" is a non-issue; integer rolling-hash arithmetic was mis-flagged as string concatenation; `raceFirst` keeps its `.then`/`.catchError` chain because awaiting would serialize its deliberately-concurrent producers. Every remaining `// ignore:` now carries a `-- rationale`, and dead `// ignore: require_ios_deployment_target_consistency` directives (that rule is disabled project-wide) were removed.
- **Maintainer note:** `saropa_lints` plugin rules require the `saropa_lints/<rule>` prefix in `// ignore:` directives to take effect — bare rule names do not reliably suppress plugin lints. Core Dart lints (e.g. `non_constant_identifier_names`) stay unprefixed.
- **Disabled the stylistic `move_variable_closer_to_its_usage` lint and removed its ~37 inline suppressions.** The rule fired on this library's deliberate pattern of declaring loop accumulators and method-scope setup variables up front, and it counts comment lines toward the declaration-to-use distance (so the explanatory comments added below tripped it further). Rather than carry ~37 `// ignore:` directives for one v7 stylistic rule, it is now `false` in `analysis_options.yaml` and the redundant suppressions were deleted. `dart analyze` stays at 0.

**Documentation**

- **Added dartdoc to every public member that previously lacked one — `public_member_api_docs` reports 0 across all of `lib/` (410 members documented).** Coverage spans every package directory: extensions, top-level utility functions, named/unnamed/factory constructors, getters, fields, typedefs, and enum values. Non-trivial public functions received fenced `Example:` blocks; getters, constructors, and fields received concise purpose-stating one-liners that document edge cases, nullability, and malformed-input behavior rather than restating the member name. Docs only — no code, signature, or logic changes. The `public_member_api_docs` lint was enabled temporarily to find and verify the complete set, then returned to its prior `false` setting (a follow-up may keep it enabled to lock in coverage).
- **Documented recursion-depth limits on the public deep-structure utilities.** `deepEquals`, `deepMerge`, `deepCopyMap`/`deepCopyList`, `flattenKeys`, `removeKeys`, `canonicalizeJson`, `flattenDeep`, and `simpleHash` recurse to their input's nesting depth; their dartdoc now warns against untrusted, arbitrarily-deep input (stack-exhaustion risk). `dfs` notes that `maxDepth` bounds the recursion, and `flattenHierarchy` notes it assumes an acyclic parent graph (a cycle would recurse without bound). No behavior changed — these are honest caveats, not guards. The audit's other "possible recursion" flags were reviewed and are either correct, bounded-by-design algorithms (union-find with path compression, trie, glob, Douglas-Peucker) or false positives (e.g. `clear()`/`add()` calling same-named methods on a field, `UrlExtensions.tryParse` delegating to `Uri.tryParse`).
- **Added explanatory inline (`//`) comments to non-obvious logic in ~40 genuinely-complex methods across `lib/` (string, parsing, num, collections, stats, graph, datetime, map, validation, uuid).** Each comment explains a rationale, invariant, edge case, or spec rule a reader cannot infer from the code — for example: the OR-as-AND term handling in `parseSearchQuery`, the void-element tag stack in `safeHtmlExcerpt`, the grapheme-vs-code-unit word break in `wordWrap`, and the LCS DP backtrack/tie-break in `_myers`; the RFC 4180 quote rule in `parseCsvLine`, the Luhn doubling shortcut, the ISBN-10 positional weights, the semver pre-release precedence, and the percentile "type 7" interpolation; the Levenshtein two-row space optimization and transposition guard, Kahn's-algorithm topological order with cycle detection, and the Douglas-Peucker keep/discard recurrence; ISO-8601 week anchoring in `parseIsoWeekString`, the path-safety depth-counter invariant, and the RFC 4122 version/variant bit-twiddling in `generateUuidV4`. Comments only — no code, signature, or logic changes. Methods that were already self-explanatory (e.g. `breakLongWords`, `prettyPrint`, `semver.parse`, `jsonDiffShallow`, `bucketAggregate`) were deliberately left uncommented rather than padded with filler.

**Tests**

- **Added unit-test coverage for previously-untested public API in `lib/stats/`, `lib/num/`, and `lib/niche/`.** Created 16 new `test/stats/` files (the directory had no tests at all) covering bucketed aggregates, confidence intervals, Pearson correlation, z-score/min-max normalization, one-hot/bucketize encoding, funnel conversion, linear regression, log/exp transforms, metric roll-ups, moving averages, MAD outliers, percentile rank, quantile summaries, retention-by-day, robust stats (median/MAD/trimmed mean), and stratified/systematic sampling. Added `test/num/num_locale_utils_test.dart` and `test/num/num_more_extensions_test.dart`, and extended existing num tests with the previously-uncovered `minOf`/`maxOf`/`safeDivide` free functions, `floorToMultiple`/`ceilToMultiple`, `count`, `isInRangeInclusive`, and `ArgumentError`/empty-input edge cases. Added 7 dedicated `test/niche/` files (checksum, color luminance/contrast, hash, name, natural sort, niche-more byte/hex/mask helpers, pad/format, random string, string diff). Floating-point assertions use `closeTo` with hand-computed expected values; all assertions pin actual expected values. Full run: `flutter test test/stats/ test/num/ test/niche/` → 416 tests, all passing, no skips. No `lib/` or `analysis_options.yaml` changes.
- **Added unit-test coverage for previously-untested public API in `lib/parsing/` and `lib/validation/`.** Created the `test/validation/` directory (it had no tests at all) with 13 files and added 21 dedicated `test/parsing/` files alongside the existing smoke-test file. Coverage pins exact return values for every public function, method, getter, and constructor across both directories — parsers/validators are tested with both valid and malformed inputs and the exact result for bad data (e.g. ISBN-10/13 valid + altered-check-digit, Luhn valid + tampered, IPv4/CIDR membership, JWT structure + payload decode, semver parse/compareTo precedence, varint encode/decode round trips, size parse/format boundaries, password strength bands, path-traversal safety). One bug surfaced and was fixed (see Fixed, above): `detectCsvDialect('')` returned a tab delimiter though its dartdoc specifies comma; the test now asserts the corrected comma behavior. Full run: `flutter test test/validation/ test/parsing/` → 456 passing, 1 skipped, 0 failing. No `lib/` or `analysis_options.yaml` changes.
- **Added unit-test coverage for previously-untested public API in `lib/datetime/`, `lib/list/`, `lib/map/`, `lib/url/`, `lib/uuid/`, `lib/testing/`, and `lib/base64/`.** Created 22 new test files for the source files that had no test importing them: datetime arithmetic/calendar/comparison/more/timezone extensions, the injectable clock, period split, relative-date bucket, time rounding, and timebox utilities; list default-empty/lower/seeded-shuffle/top-K extensions; map "more" extensions; URL path-more/build/encode utilities; UUID v4 generation; debug/testing helpers; and both gzip codec variants (`dart:io` round-trip and the always-null stub). Assertions pin exact values — explicit `DateTime(y, m, d)` construction (leap day, month-end, year-boundary) with no `DateTime.now()` in assertions, UTC instants for the timezone-offset string, and structural checks (format, version/variant nibbles, uniqueness) for the random UUID. Two real findings: (1) `timebox` leaks an unhandled async error on timeout and when `fn` throws — the awaited future resolves correctly but a second error escapes to the zone, so those two tests are `skip`ped with `possible bug:` notes; (2) `MapFromIterableExtension.toMapWith` puts its K/V on the extension rather than the method, so the result is always `Map<dynamic, dynamic>` at the call site (documented in-test; values are correct). Documented-behavior tests pin actual outputs where Dart APIs surprise: `ListTopKExtensions.topK(k)` returns the full list UNSORTED when `k >= length`, `prettyPrint` gives top-level map entries no leading pad, and `buildUri`/`stripFragment` render a trailing `#` from `Uri.replace(fragment: '')` while correctly clearing the fragment content. Skipped (nothing testable): `lib/html/html_entity_data.dart` (pure const data) and `lib/base64/`, `lib/uuid/`, `lib/html/` files already covered. Full run: `flutter test test/datetime/ test/list/ test/map/ test/url/ test/uuid/ test/testing/ test/base64/ test/html/` → 1742 passing, 2 skipped, 0 failing. No `lib/` or `analysis_options.yaml` changes.
- **Added unit-test coverage for all 39 source files in `lib/collections/` (the `test/collections/` directory had no tests at all).** Created 39 new test files — one per source file — pinning exact return values for every public function, method, getter, and constructor: graph/DP algorithms (disjoint-set, knapsack 0/1 with reconstruction, LIS/LCS-substring, weighted/greedy interval scheduling, set cover), streaming/online structures (ring buffer overwrite semantics, reservoir + seeded shuffle with fixed `Random` for determinism, online Welford mean/variance, stream quantile, Bloom filter no-false-negatives, dedup-with-expiry), and tabular/collection utilities (bimap, multiset union/intersection/difference, trie, pivot/unpivot, columnar↔row conversion, histogram fixed/quantile bins, sliding-window aggregates, top-K by key, n-way merge, rolling hash, time bucketing, window functions). Edge cases covered empty/single/duplicate inputs, boundary capacities, and Unicode where relevant. One bug was found and fixed (see Fixed, above): `damerauLevenshteinDistance` scored a pure adjacent transposition (`"ab"→"ba"`, `"ca"→"ac"`, `"abc"→"acb"`) as 2 instead of 1 (two rolling rows are insufficient for OSA — it needs three); it now uses three rolling rows and those transposition tests pass. Knapsack/empty-result assertions destructure the returned record because a record holding a `List` does not compare structurally with `==`. Full run: `flutter test test/collections/` → 367 passing, 3 skipped, 0 failing; `flutter analyze test/collections/` clean. No `lib/` or `analysis_options.yaml` changes.
- **Added unit-test coverage for all 15 source files in `lib/graph/` (the `test/graph/` directory had no tests at all) and the 13 previously-untested source files in `lib/iterable/`.** Created 15 new `test/graph/` files and 13 new `test/iterable/` files, pinning exact return values for every public function, method, getter, and constructor. Graph coverage builds small concrete graphs and asserts exact algorithm results: topological sort of a known DAG (and cycle/self-loop detection returning null), BFS/DFS visit order + per-node depths + `maxDepth` capping, connected components of disjoint pairs, A*/Dijkstra/Floyd–Warshall/critical-path shortest- and longest-path distances and predecessor chains, Kruskal MST edge selection + cost + forest handling, bipartite 2-coloring (odd cycle rejected, even cycle accepted), Douglas–Peucker keep/discard by epsilon, LCA/tree-depths over an explicit parent array, hierarchy flatten/build, graph edge diff, and the DAG scheduler's priority reordering. Iterable coverage pins exact resulting collections for cartesian product, three-way diff, first/last-where-or-else, deep flatten by depth, group-by-transform, indexed map/fold, min/max-by (with first-on-tie), the "more" extensions (take/drop-last, replace, cycle, pad, unzip, segment, consecutive pairs, arg-min/max, all-equal, count-by, scan), all-pairs, sort-by-then-by, split-at/-first-where, symmetric difference, and the `Occurrence` value class (`==`/`hashCode`/`toString`/map-key). Skipped (nothing newly testable): the 4 `lib/iterable/` files already covered by existing tests (`iterable_extensions`, `iterable_list_ops_extensions`, `comparable_iterable_extensions`, `run_length_utils`) and `iterable_flatten_extensions.flatten()` (already exercised via the existing `iterable_extensions` test). No bugs found. Full run: `flutter test test/graph/ test/iterable/` → 349 passing, 0 skipped, 0 failing; `dart analyze test/graph/ test/iterable/` clean. No `lib/` or `analysis_options.yaml` changes.
- **Added unit-test coverage for the 36 previously-untested source files in `lib/string/`.** Created 36 new `test/string/` files — one per source file that had no test importing it — pinning exact return values for every public function, method, getter, extension method, and constructor. Coverage spans text utilities (acronym/code-block/URL/curly-brace extractors, email-reply-quote stripper, HTML sanitizer/safe-excerpt, Markdown→plain and snippet, sentence/word tokenizer, smart excerpt-around-query, near-duplicate clustering, sensitive-data scrubber, slug deduper, spelling-tolerant key lookup, human-name parser, search-query parser, search index, template engine, text chunker/fingerprint/normalize-pipeline/similarity, fuzzy search, did-you-mean), the diff stack (Myers line diff with merged ops, edit-script apply with conflict detection, ANSI/HTML/plain unified-diff renderer), n-gram generators, and the value classes (`BetweenResult`, `FuzzySearchUtils`, `QueryTerm`, `HumanNameParserUtils`, `UrlExtractUtils`, `SensitiveScrubUtils`, `DiffOp`/`DiffOpKind`, `ApplyPatch*`, `SearchIndexUtils`) plus the case-acronym, lower, manipulation, more, text, analysis, and unicode String extensions. Assertions pin hand-computed values (cosine-similarity rounding handled with `closeTo`; ANSI/non-breaking control chars built via `String.fromCharCode` to keep the source bytes clean); time-jittered helpers (`obscureText`, `getRandomChar`) assert bounds/membership; `textFingerprint`'s `hashCode`-derived value is tested for determinism/empty-zero rather than a magic number. One bug was found and fixed (see Fixed, above): `SearchQueryParserUtils.parseSearchQuery` kept the leading `-` in the term text for a negated word before a quoted phrase; it now strips it consistently with the trailing-words branch and the test passes. Full run: `flutter test test/string/` → 2025 passing, 1 skipped, 0 failing. No `lib/` or `analysis_options.yaml` changes.


---

## [1.1.4]

We cleared three ambiguous-extension clashes that could break importing the package, and documented and tested the nullable helpers that shipped undocumented.
[log](https://saropa.com/developers/saropa-dart-utils/changelog/1.x/#v1-1-4)

### Fixed

- **Ambiguous extension clash** — renamed the `T?.toListIfNotNull()` method in `lib/object/nullable_more_extensions.dart` to `toListOrEmpty()`. It collided with the older, tested `MakeListExtensions.toListIfNotNull()` in `lib/list/make_list_extensions.dart` — both extended `T?` with the same method name, so any consumer importing the package's barrel hit an ambiguous-extension error. The two have different semantics: `toListIfNotNull()` returns `List<T>?` (`null` for a null receiver); `toListOrEmpty()` returns `List<T>` (empty list for a null receiver). The new name matches its behavior, since "if not null" wrongly implied a nullable result.

- **Ambiguous extension clash — `String.truncateWithEllipsis()`** (BUG-002) — removed the duplicate code-unit-based `truncateWithEllipsis(int maxLength, [String ellipsis])` from `StringLowerExtensions` (`lib/string/string_lower_extensions.dart`). It collided with the established, grapheme-aware `StringExtensions.truncateWithEllipsis(int? cutoff)` — both `on String`, both exported from the barrel — so consumers hit an ambiguous-extension error. Beyond the clash, the two diverged silently for emoji / multi-byte input (UTF-16 code units vs grapheme clusters), so the Unicode-correct version was kept. Added an emoji grapheme regression test.

- **Ambiguous extension clash — `String.escapeForRegex()`** (BUG-003) — removed the duplicate `escapeForRegex()` (and its now-unused private `_regexSpecialCharsRegex`) from `StringManipulationExtensions` (`lib/string/string_manipulation_extensions.dart`). It collided with the canonical, tested `StringRegexExtensions.escapeForRegex()` — both `on String`, both exported from the barrel. Output is identical for all input, so no behavior changes. `string_extensions.dart` now re-exports `string_regex_extensions.dart` so the method stays reachable via that file unchanged.

### Internal

**Documentation and tests**

- **`nullable_more_extensions.dart` documentation and coverage** — added dartdoc with examples to every public member that previously had none (`whenNonNull`, `mapNonNull`, `orElse`, `tryCast`, `isType`, `asTypeOr`, `firstOfType`) and added a full test file (`test/object/nullable_more_extensions_test.dart`, 33 cases) covering each, including null receivers, falsy-but-non-null values, type mismatches, and the empty-list / no-match paths. The file shipped with no tests and no docs in the roadmap batch.


---

## [1.1.3] - 2026-05-22

Publishing works again: we declared a dependency that was only transitive and fixed the static-analysis score that had been quietly blocking pub.dev.
[log](https://saropa.com/developers/saropa-dart-utils/changelog/1.x/#v1-1-3)

### Fixed

- **Publishing** — declared `meta` as a direct dependency (it was only transitive). The library imports `package:meta/meta.dart` across 118 files, and pub.dev rejects publishing a package that imports a library it only depends on transitively. This had silently failed every publish since 1.0.6 (the last version actually on pub.dev): the GitHub Actions workflow masked `dart pub publish`'s exit-65 validation error and reported the run green while pub.dev received nothing.

- **Static analysis score** — wrapped 52 single-statement `if`/`else`/`for`/`while` bodies in braces across 38 files in `lib/` to satisfy `curly_braces_in_flow_control_structures`. pub.dev's pana enforces this lint via the analysis server (which loads the `saropa_lints` plugin), but `dart analyze` CLI does not load plugins, so the violations were invisible locally while docking the "Pass static analysis" score to 40/50. The rule is now also enabled explicitly in `analysis_options.yaml` so `dart analyze` and CI catch any recurrence before publish.

### Internal

**Tooling**

- **`scripts/publish.py` post-publish verification (v2.7)** — added STEP 14, which polls pub.dev's per-version API until the new version is actually live, using the triggered workflow run's conclusion as a fast-fail signal. The script now exits non-zero and prints recovery steps when a release never reaches pub.dev, instead of declaring success the moment the tag is pushed. A workflow that reports success while pub.dev never serves the version (the exit-65 mask signature) is reported as a failure.

**CI**

- **`.github/workflows/publish.yml`** — removed `|| [ $? -eq 65 ]` from the dry-run and publish steps so a validation failure fails the workflow instead of being masked as a green run.


---

## [1.1.2]

A version bump to push a release through publishing.
[log](https://saropa.com/developers/saropa-dart-utils/changelog/1.x/#v1-1-2)

---

## [1.1.1]

We fixed an invalid record return type and made map-key collisions explicit, so two source keys that collapse to one string no longer silently drop a value.
[log](https://saropa.com/developers/saropa-dart-utils/changelog/1.x/#v1-1-1)

### Fixed

- **`parseVersion`** — removed invalid named positional fields from record return type `(int major, int minor, int patch)` → `(int, int, int)` to fix `invalid_field_name` analyzer error.
- **`MapExtensions.toMapStringDynamic`** (BUG-010) — added `throwOnDuplicate` parameter so callers can detect when two source keys collapse to the same `String` (e.g. `int` `1` and `String` `'1'`) instead of silently losing a value. Collision policy is now explicit: `throwOnDuplicate` throws `ArgumentError`, `ensureUniqueKey` keeps the first value, default keeps the last. Behavior is unchanged for existing callers.

### Internal

**Tooling**

- **`reports/organize_reports.py`** — local copy of shared report organizer script, tracked in git via `.gitignore` negation pattern while keeping generated report files ignored.
- **`scripts/publish.py` pre-publish quality audit (v2.5)** — the audit phase now runs two additional checks before publishing and reports the top 10 of every category to the terminal (full results logged to the report file): inline code-comment density per method (flags branch/loop/variable-heavy methods that lack `//` explanations) and per-parameter unit test coverage (flags methods tested by fewer than `params + 1` test blocks). Analyzer findings now include the actual messages, not just counts. The post-audit prompt changed from `Continue? [y/N]` to **ignore / retry / abort**, where `retry` re-runs all checks after fixes and `abort` (the default) cancels.

**Lint**

- **Lint cleanup** — cleared `saropa_lints` diagnostics across several files:
  - `string_extensions.dart` — `prefer_single_quotes` in `wrapWith` interpolation.
  - `parsing/hex_color_utils.dart`, `parsing/luhn_utils.dart` — `move_variable_closer_to_its_usage`: relocated function-local consts to their use sites to tighten scope.
  - `map/map_diff_utils.dart` — `move_variable_closer_to_its_usage`: moved `removed` declaration to just before the second loop (its only use).
  - `map/map_extensions.dart` — `prefer_cascade_over_chained` on consecutive `StringBuffer.write` calls; `avoid_ignoring_return_values` and `document_analyzer_ignore_rationale` on the recursive `removeKeys` and `update`/`putIfAbsent` suppressions.
  - `iterable/occurrence.dart`, `string/between_result.dart`, `iterable/iterable_extensions.dart`, `list/unique_list_extensions.dart` — `document_analyzer_ignore_rationale`: added inline rationale to existing `// ignore:` directives.

**Verified**

- **`UuidUtils.addHyphens`** (BUG-017) — confirmed hex-content validation (32-char non-hex strings now return `null` instead of producing a fake UUID) and added regression tests for non-hex, mixed-case, and punctuation inputs.

**Documentation**

- **CHANGELOG split** — moved entries for `0.5.9` and earlier into `CHANGELOG_HISTORY.md`, and collapsed non-user-facing items (lint, tests, refactoring, documentation, tooling) into per-version `Maintenance` blocks.
- **`String.between`** (BUG-029) — documented that an empty `end` delimiter is treated as "not found", so the `endOptional` rules apply (returns the tail after `start` by default, empty string when `endOptional: false`).
- **`String.betweenResult`** (BUG-021) — clarified in tests that it returns the *outermost* match (first `start` to last `end`), contrasting with `between()` which returns the first balanced pair.

**Tests**

- **`List.takeSafe`** (BUG-023) — added tests pinning the documented non-standard default (`takeSafe(0)` returns the original list; opt into Dart `take(0)` semantics with `ignoreZeroOrLess: false`).
- **`DateTime.weekNumber` / `numOfWeeks`** (BUG-024) — added exact ISO 8601 boundary tests (Jan 1 2010 → week 53 of 2009, Dec 31 2012 → week 1 of 2013, Jan 4 always week 1, 53-week-year detection).
- **`num.length()`** (BUG-030) — added tests for scientific-notation behavior at magnitudes ≥ 1e21 and the `BigInt` workaround for true digit counts.
- **`date_time_range_utils_test`** (BUG-026) — removed a duplicate "5th Monday of February doesn't exist" test and corrected a test name that said "returns true" while asserting `isFalse`.
- **BUG-020** — verified the previously-flagged methods (`getFirstDiffChar`, `hasInvalidUnicode`, `removeInvalidUnicode`, `collapseMultilineString`, `splitCapitalizedUnicode`, `isVowel`, `pluralize`, `endsWithPunctuation`, `endsWithAny`, `removeSingleCharacterWords`) all have dedicated test groups.

**Restored**

- **Deleted bug reports and lint assessments recovered from git history** into `plans/history/<deletion-date>/`. Restored 41 files keyed by the date they were deleted: `plans/history/2026.03.06/` holds 25 resolved bug reports (`BUG-001`…`BUG-034`, the subset not still open in `bugs/`), 11 lint-rule assessments, `INDEX.md`, `20260223_legitimate_fixes_report.md`, and `verify_documented_parameters_exist.md`; `plans/history/2026.02.22/` holds `avoid_very_long_length_files.md` and an earlier `verify_documented_parameters_exist.md`. Files whose content survives as renamed descendants in `plans/history/` (e.g. `avoid_duplicate_cascades`, `prefer_iterable_of`, `prefer_parentheses_with_if_null`) were not duplicated.


---

## [1.1.0]

We dropped a `dart:io` dependency (you now pass the locale yourself), expanded HTML entity decoding to 278 named entities, and fixed a couple of async and name-collision bugs.
[log](https://saropa.com/developers/saropa-dart-utils/changelog/1.x/#v1-1-0)

### Breaking

- **`DateTimeUtils.isDeviceDateMonthFirst()`** renamed to **`isDateMonthFirst({required String localeName})`** — removes `dart:io` dependency; caller now passes the locale string.

### Enhanced

- **HtmlUtils entity expansion**: Replaced 35-entity regex-based `replaceAll` decoder with single-pass O(1) Map-lookup scanner covering 278 HTML5 named entities (268 from `html_unescape` v2.0.0 basic set + 10 beyond Latin-1: trade, euro, bullet, ellipsis, dashes, typographic quotes). Supports all numeric entities (decimal `&#65;` and hex `&#x41;`), legacy no-semicolon forms per HTML5 spec, and validates Unicode scalar values including surrogate rejection. Entity data derived from Filip Hracek's `html_unescape` package (BSD-3-Clause). Tests expanded from 31 to 49.

### Fixed

- **AsyncBarrierUtils**: fixed `StateError` when accessing `.future` after barrier already completed (double-complete guard).
- **retryWithBackoff name collision**: renamed `retryWithBackoff` in `retry_policy_utils.dart` to `retryWithJitter` to avoid conflict with `retry_utils.dart`.

### Internal

**Lint**

- **avoid_platform_specific_imports** linter: removed `dart:io` from `date_time_utils.dart` (locale parameter) and `base64_utils.dart` (conditional imports for gzip).
- **avoid_stack_trace_in_production** linter: removed `stackTrace` from `dev.log()` calls in 7 files (`retry_policy_utils`, `retry_utils`, `timeout_fallback_utils`, `timeout_policy_utils`, `timebox_exception`, `parse_list_utils`, `url_encode_utils`). Error objects are still logged; stack traces are no longer exposed per OWASP M10.
- **ambiguous_export**: resolved `AsyncAction` name collision between `async_semaphore_utils.dart` and `async_mutex_utils.dart`; mutex now imports from semaphore.

**Refactoring**

- **Typedef duplication**: consolidated `AsyncProducer`, `FutureSupplier`, and `AsyncAction` (all `Future<T> Function()`) into single `AsyncAction` typedef in `async_semaphore_utils.dart`.


---

## [1.0.8+1]

A large expansion of the library (collections, graph, stats, validation, async, parsing, and many more string utilities), plus documentation and lint fixes.
[log](https://saropa.com/developers/saropa-dart-utils/changelog/1.x/#v1-0-8-build-1)

### Added

New and expanded APIs (all exported from `package:saropa_dart_utils`):

- **Collections** (`lib/collections/`): lis_utils, lcs_substring_utils, sliding_window_aggregate_utils, reservoir_sampling_utils, interval_scheduling_utils, trie_utils, disjoint_set_utils, damerau_levenshtein_utils, knapsack_utils, bloom_filter_utils, nway_merge_utils, ring_buffer_utils, multiset_utils, online_mean_variance_utils, histogram_utils, difference_array_utils, bimap_utils, kmeans_utils, weighted_interval_utils, greedy_set_cover_utils, chunk_overlap_utils, pivot_unpivot_utils, run_detection_utils, stream_quantile_utils, inverted_index_utils, top_k_heap_utils, time_bucket_utils, multi_criteria_sort_utils, columnar_view_utils, window_functions_utils, balanced_partition_utils, bin_packing_utils, prefix_frequency_utils, rolling_hash_utils, dedup_set_expiry_utils, string_pool_utils, row_column_table_utils, priority_map_utils, seeded_shuffle_utils.
- **Graph** (`lib/graph/`): graph_utils, bfs_dfs_utils, dijkstra_utils, astar_utils, connected_components_utils, line_simplify_utils, hierarchy_utils, floyd_warshall_utils, topological_sort_utils, mst_utils, critical_path_utils, bipartite_utils, tree_utils, graph_diff_utils, dag_scheduler_utils.
- **Stats** (`lib/stats/`): robust_stats_utils, moving_average_utils, data_normalization_utils, quantile_summary_utils, correlation_utils, linear_regression_utils, bucketed_aggregate_utils, confidence_interval_utils, funnel_utils, outlier_mad_utils, percentile_rank_utils, retention_utils, sampling_utils, metric_rollup_utils, log_transform_utils, feature_encoding_utils.
- **Validation** (`lib/validation/`): validation_error_utils, path_validator_utils, input_shaping_utils, guard_utils, cross_field_validation_utils, safe_temp_name_utils, password_strength_utils, pii_detector_utils, data_redaction_utils, safe_parse_utils, typed_positive_utils, ip_cidr_utils, jwt_structure_utils.
- **String** (extensions + utils): levenshtein_utils, string_slug/mask/template/regex/wildcard/line/wrap/indent/replace_n/highlight/csv/ansi/words/key_value/split/unicode/case_acronym_extensions; glob_utils, soundex_utils; myers_diff_utils, diff_render_utils, apply_patch_utils, ngram_utils, slug_dedup_utils, fuzzy_search_utils, excerpt_utils, text_similarity_utils, sensitive_scrub_utils, text_chunk_utils, html_sanitizer_utils, tokenize_sentences_utils, markdown_plain_utils, search_query_parser_utils, code_block_extract_utils, url_extract_utils, safe_html_excerpt_utils, template_engine_utils, acronym_extract_utils, text_normalize_pipeline_utils, duplicate_doc_utils, human_name_parser_utils, search_index_utils, markdown_snippet_utils, text_fingerprint_utils, spelling_key_lookup_utils, email_quote_strip_utils, did_you_mean_utils.
- **Async**: debounce_utils, delay_utils, memoize_future_utils, retry_utils, sequential_async_utils, throttle_utils, timeout_fallback_utils, batch_async_utils, cancel_previous_exception (cancelPrevious + CancelPreviousException), async_semaphore_utils, async_mutex_utils, stream_buffer_utils, exponential_backoff_utils, retry_policy_utils, batch_flush_utils, circuit_breaker_utils, async_barrier_utils, timeout_policy_utils, race_cancel_utils, idempotent_async_utils, stream_window_utils, heartbeat_utils.
- **Parsing**: csv_parse_utils, email_validation_utils, hex_color_utils, isbn_utils, luhn_utils, parse_bool_utils, parse_list_utils, phone_normalize_utils, semver_utils, size_parse_utils, validate_non_empty_utils, version_parse_utils, version_compare_utils, parsing_more_utils, config_precedence_utils, csv_dialect_utils, parser_error_utils, canonicalize_json_utils, changelog_section_utils, json_diff_patch_utils, nested_query_parser_utils, varint_utils.
- **DateTime**: date_time_more_extensions, time_rounding_utils, relative_date_bucket_utils, period_split_utils, injectable_clock_utils, timebox_exception (timebox + TimeboxException) (plus existing bounds, business days, duration format/parse, relative, fiscal, week, timezone, clamp, list, overlap).
- **Map**: map_pick_omit_extensions, map_more_extensions (plus existing deep merge/deep/utils, default, diff, flatten, from_entries, invert, merge, nested, transform, nullable).
- **List**: list_lower_extensions, list_default_empty_extensions (plus existing binary search, rotate, string, nullable, of_list, make_list, unique).
- **Num**: num_more_extensions (plus existing math, clamp, compact_parse, format, iterable, lerp, locale, min_max, modulo, prime, factorial, range, round_multiple, safe_division, stats, utils).
- **Object / pipe**: pipe_compose_utils, nullable_more_extensions (plus existing assert, cast, coalesce, copy_with_defaults, default_value_extensions, identity, pipe, require, shallow_copy).
- **Niche**: hash_utils, string_diff_utils, checksum_utils, natural_sort_utils, uuid_v4_utils, niche_more_utils (plus color_utils, name_utils, pad_format_utils, random_string_utils).
- **URL/Path**: path_more_utils (plus path_extension, path_join, url_absolute, url_build, url_encode, url_extensions, url_query).
- **Caching**: lru_cache, memoize_sync_utils, size_limit_cache, ttl_cache.
- **Regex**: regex_common_utils, regex_match_utils.
- **Testing**: debug_utils (exported from barrel).
- **Scanner tool** (`tool/suggest_saropa_utils.dart`): CLI to suggest saropa_dart_utils replacements (e.g. `x == null || x.isEmpty` → `x.isNullOrEmpty`). Options: `[path]`, `--help`, `--version`. Core in `tool/suggest_saropa_utils_lib.dart`; tests in `test/tool/suggest_saropa_utils_test.dart`.

### Fixed

- **avoid_nullable_interpolation** in `string_regex_extensions.dart`: `escapeForRegex()` now uses `m.group(0) ?? ''` so the result never contains `\null`.

### Internal

**Documentation**

- Lint-resolution details from `bugs/history/` reflected in dartdoc, unit tests, and CHANGELOG entries (1.0.7, 1.0.8).
- Lint rule rationale in `analysis_options_custom.yaml`: `avoid_barrel_files`, `avoid_non_ascii_symbols`, `avoid_static_state`, `avoid_unmarked_public_class`; `avoid_default_tostring` satisfied by `Swipe.toString()`. Six more rules resolved: `avoid_collapsible_if`, `avoid_complex_conditions`, `avoid_redundant_else`, `avoid_medium_length_files`, `avoid_long_parameter_list`, `avoid_similar_names`.

**Tests**

- Swipe.toString(), MapNullableExtensions (isMapNullOrEmpty, isNotMapNullOrEmpty), GestureUtils (getSwipeSpeed, swipeMagnitudeThresholds), obscureText, hasInvalidUnicode/removeInvalidUnicode (invalid code point 56327). Additional tests for new collections, graph, stats, validation, string, and async modules.


---

## [1.0.8] - 2026-02-24

In this release we introduce typed result classes for common operations, split JSON utilities into focused modules, and bring the code in line with lints (named parameters, narrower exceptions, @useResult). We aimed for clearer structure and safer APIs.
[log](https://saropa.com/developers/saropa-dart-utils/changelog/1.x/#v1-0-8)

### Added

- **`Occurrence<T>` class** (`lib/iterable/occurrence.dart`): typed result for `mostOccurrences()` and `leastOccurrences()` methods, replacing record return types
- **`BetweenResult` class** (`lib/string/between_result.dart`): typed result for `betweenResult()`, `betweenResultLast()`, and bracket-extraction methods, replacing record return types
- **`GestureUtils`** (`lib/gesture/gesture_utils.dart`): extracted swipe speed/magnitude classification into standalone utility class with public thresholds
- **`JsonEpochScale` enum** (`lib/json/json_epoch_scale.dart`): epoch timestamp scale (seconds, milliseconds, microseconds) extracted from `json_utils.dart`
- **`JsonIterablesUtils`** (`lib/json/json_iterables_utils.dart`): generic JSON encoding for iterables
- **`JsonTypeUtils`** (`lib/json/json_type_utils.dart`): 13 type-safe JSON conversion methods (lists, strings, ints, doubles, booleans, dates, epochs) extracted from `json_utils.dart`
- **`@useResult` annotations**: Added to 40+ public methods across string, datetime, gesture, json, list, map, num, and other extensions to prevent silent discard of return values
- **`KeyExtractor<T, E>` typedef**: for `toUniqueBy`/`toUniqueByInPlace` parameters (`prefer_typedefs_for_callbacks`)
- **`Swipe.toString()`**: Added string representation for debugging

### Changed

- **`Swipe` constructor**: Changed from positional to required named parameters (`prefer_all_named_parameters`)
- **Boolean parameter renames** (`prefer_boolean_prefixes`): `testDecode` → `shouldTestDecode`, `allowEmpty` → `shouldAllowEmpty`, `cleanInput` → `shouldCleanInput`, `inclusive` → `isInclusive`, `startOfDay` → `isStartOfDay`, `roundUp` → `shouldRoundUp`
- **Exception narrowing** (`avoid_catch_all`): Replaced bare `catch (e)` with specific exception types (`on FormatException`)
- **`dynamic` → `Object?`**: Replaced `dynamic` return types in JSON decode methods (`avoid_dynamic_type`)
- Added `T extends Object` constraint to `GeneralIterableExtensions` generic parameter

### Internal

**Refactoring**

- **`json_utils.dart` split**: Extracted type conversions, epoch scale, and iterable encoding into 3 focused modules for modularity
- **Abstract final classes**: Converted static-only utility classes to `abstract final` to prevent instantiation and inheritance
- **Lint compliance**: Extracted `_writeFormattedValue` helper from `formatMap` using Dart 3 switch pattern matching
- **Lint compliance**: Eliminated logic duplication — `inRange` now delegates to `isBetween`; replaced inline leap-year math with `DateTimeUtils.isLeapYear()` reuse
- **Lint compliance**: Extracted hardcoded `Duration` constants (`_oneDay`, `_oneMicrosecond`) per `avoid_hardcoded_durations`
- **Refactoring**: Extracted helper methods in `date_time_utils.dart` (`_pluralLabel`, `_joinWithAnd`, `_buildDurationParts`) and replaced switch statements with constant set lookups

**Lint**

- **Lint compliance**: Resolved `prefer_all_named_parameters` across `isNthDayOfMonthInRange`, `getGreatGrandchild`, `getGreatGrandchildString`, `mapToggleValue`, `mapAddValue`, `mapRemoveValue`, `mapContainsValue`
- **Lint compliance**: Resolved `prefer_class_over_record_return` across 5 extension files by replacing record types with named classes
- **Lint compliance**: Resolved `prefer_parentheses_with_if_null` in `string_between_extensions.dart`
- **Lint compliance**: Resolved `prefer_typedefs_for_callbacks` and `prefer_extracting_function_callbacks` in unique list and map extensions
- **Lint compliance**: Used `List.generate` for pre-allocated day lists (`require_list_preallocate`)
- **Lint compliance**: Avoided parameter mutation — use local `resolvedNow` instead of reassigning `now`
- Updated `analysis_options.yaml` and `analysis_options_custom.yaml` lint configurations

**Tests**

- Added comprehensive test suite for `JsonTypeUtils` (60+ test cases)
- Updated tests for renamed boolean parameters across json, datetime, gesture, and enum tests
- Lint violations reduced from ~10,000 to ~30


---

## [1.0.7] - 2026-02-22

We split the large string and date-time extension files into smaller modules (everything stays backward compatible), fixed a bunch of lints, and switched to proper test matchers. The codebase is easier to work in and the linter is quieter.
[log](https://saropa.com/developers/saropa-dart-utils/changelog/1.x/#v1-0-7)

### Fixed

- **Performance**: cached `toLowerCase()` call in `toBoolNullable`, extracted inline RegExp to top-level finals in `lowerCaseLettersOnly` and `removeSingleCharacterWords`

### Internal

**Lint**

- **Lint compliance**: Resolved 10 lint rule categories across 4 files:
  - `avoid_nested_conditional_expressions` (5): refactored nested ternaries to if-else in wrap methods
  - `avoid_redundant_else` (2): removed redundant else in `getFirstDiffChar`, `toBoolNullable`
  - `prefer_switch_expression` (2): converted `isVowel`, `grammarArticle` to switch expressions
  - `avoid_string_concatenation_loop` (1): replaced string concat with StringBuffer in `splitCapitalizedUnicode`
  - `avoid_duplicate_string_literals` (1): reused `_alphaOnlyRegex` in `lettersOnly`
  - `prefer_correct_identifier_length` (1): renamed `r` to `deduplicateRegex` in `replaceLineBreaks`
  - `missing_use_result_annotation` (1): added `@useResult` to `makeNonBreaking`
  - `no_magic_string` (1): extracted grammar article prefixes to named constants
  - `avoid_long_length_files` (2): split oversized files (see Refactoring below)
  - `avoid_very_long_length_files` (1): split `string_extensions.dart` (1114 lines)
- **Lint compliance (prior)**: Resolved 59 high-priority warnings across 9 saropa_lints rules:
  - `avoid_type_casts` (7): replaced `as` casts with `is` checks in map/json utils
  - `verify_documented_parameters_exist` (31): fixed stale dartdoc references
  - `avoid_string_substring` (9): replaced `substring()` with `substringSafe()`
  - `prefer_iterable_of` (5): replaced `.from()` with `.of()` for type safety
  - `avoid_duplicate_cascades` (3): refactored UUID StringBuffer to `List.join()`
  - `avoid_nullable_interpolation` (1): added `??` fallback in `escapeForRegex`
  - `avoid_unsafe_cast` (1): used type promotion in `make_list_extensions`
  - `avoid_wildcard_cases_with_sealed_classes` (1): narrowed `num` to `int`
  - `avoid_god_class` (1): suppressed (constants namespace)

**Refactoring**

- **`string_extensions.dart`** (1114 → 4 files): Split into `string_extensions.dart` (275), `string_analysis_extensions.dart` (195), `string_manipulation_extensions.dart` (286), `string_text_extensions.dart` (296). Re-exports maintain backward compatibility.
- **`date_time_extensions.dart`** (818 → 4 files): Split into `date_time_extensions.dart` (185), `date_time_arithmetic_extensions.dart` (175), `date_time_comparison_extensions.dart` (164), `date_time_calendar_extensions.dart` (174). Re-exports maintain backward compatibility.
- **`DateConstants`**: Moved 16 top-level constants into `DateConstants` class as `static const` members for proper namespacing and consistency with `MonthUtils`, `WeekdayUtils`, and `SerialDateUtils` patterns. Added private constructor to prevent instantiation.

**Build/tooling**

- **Publish script** (`publish_pub_dev.ps1`): Hardened with smarter pre-checks — auto-fixes pubspec version when CHANGELOG is ahead, aborts early if version tag exists on remote, verifies `gh` auth status and publish workflow. Removed dead code, fixed docstrings and step numbering. Bumped to v2.2.
- Bug reports for 80+ saropa_lints rules with reproduction steps and suggestions in `bugs/`

**Tests**

- Replaced 312 raw literal matchers with proper test matchers across 19 test files (`avoid_misused_test_matchers`): `expect(x, true)` → `isTrue`, `expect(x, false)` → `isFalse`, `expect(x, null)` → `isNull`, `expect(x.length, N)` → `hasLength(N)`


---

## [1.0.6] - 2026-02-19

We ran a full bug audit and fixed 32 issues—date/time and string logic, emoji handling, and JSON/HTML edge cases. Behavior should be more reliable everywhere.
[log](https://saropa.com/developers/saropa-dart-utils/changelog/1.x/#v1-0-6)

### Fixed (32 bugs resolved — full audit)

#### Critical / Logic Errors

- **`getUtcTimeFromLocal`**: was adding offset instead of subtracting; used `floor()` instead of `truncate()` for negative fractional offsets (e.g. UTC-5:30). Return type narrowed from `DateTime?` to `DateTime` (never null).
- **`isDateAfterToday`**: was an instance method that ignored `this` entirely, only checking the `dateToCheck` parameter. Removed the parameter — now correctly checks the receiver against today. Added injectable `{DateTime? now}` for testability.
- **`randomElement`**: was using `DateTime.now().microsecondsSinceEpoch % length` (deterministic, biased). Now uses a module-level `Random` instance with `nextInt()`.
- **`isBetween`**: inclusive mode was using `==` instead of `isAtSameMomentAs` for boundary equality — boundary values were excluded.
- **`removeStart`**: case-insensitive path was calling `nullIfEmpty()` on the trimmed match, returning `null` instead of the original string on non-match.
- **`last()`**: was using rune-based indexing, splitting multi-codepoint emoji. Now uses `characters` package grapheme clusters. Also optimized: replaces `toList()` + `sublist()` with `chars.skip()` to avoid full list allocation.
- **`toDateInYear`**: was crashing with `ArgumentError` for Feb 29 → non-leap year. Now returns `null`.
- **`cleanJsonResponse`**: was unescaping `\"` before detecting outer quotes, corrupting strings like `"hello \"world\""`. Now detects outer quotes first.

#### Medium

- **`betweenResult`**: `endOptional` parameter was declared but never consulted — end-not-found always returned `null`. Now correctly returns the tail when `endOptional: true` is passed. Default changed to `false` to preserve backward compatibility.
- **`isSameDateOrAfter` / `isSameDateOrBefore`**: replaced fragile cascaded year/month/day if-chains with clean `toDateOnly()` + `!isBefore` / `!isAfter`.
- **`isJson('[]')`**: empty array was returning `true` without `allowEmpty: true`, inconsistent with empty object `{}` behavior. Now requires `allowEmpty: true` for both.
- **`isJson` colon check**: was checking `value.contains(':')` (untrimmed) instead of `trimmed.contains(':')`.
- **`formatDouble`**: no guard for negative `decimalPlaces` — `toStringAsFixed` would throw `RangeError`. Now clamps to 0–20.
- **`hasDecimals` / `formatDouble`**: did not guard against `NaN` / `Infinity` — `NaN % 1` returns `NaN` (not `0`). Now returns `false` / `'NaN'` / `'∞'` respectively.
- **`unescape` (HTML)**: `&nbsp;` was mapped to regular space (U+0020) instead of non-breaking space (U+00A0). Fixed.
- **`unescape` (HTML)**: numeric entity handler allowed surrogate codepoints (U+D800–U+DFFF) which crash `jsonEncode`. Now rejected with named constants `_surrogateMin` / `_surrogateMax`.
- **`addHyphens`**: accepted any 32-char string without validating hex content. Now validates with `_hexOnly32Regex`.
- **`exclude` / `containsAny`**: O(n×m) — converted to `Set` for O(n) lookup.
- **`toFlattenedList`**: returned `null` for empty outer but `[]` for all-empty inners. Now returns `null` consistently for empty results.

#### Low / Documentation

- **`isYearCurrent`**: hardcoded `DateTime.now()` made it untestable. Converted from getter to method with `{DateTime? now}` injectable parameter.
- **`isDateAfterToday`** / **`isToday`** etc.: same injectable `now` pattern applied for testability.
- **`weekOfYear`**: added warning in docs that value can be 0 or 53 at year boundaries; recommend `weekNumber()` for ISO 8601 compliance.
- **`isMidnight`**: now checks all time components including milliseconds and microseconds.
- **`leastOccurrences`**: corrected copy-paste doc comment that said "highest" instead of "lowest".
- **`formatPrecision`**: hardcoded `toStringAsFixed(2)` whole-number check now uses the actual `precision` parameter.
- **`betweenResult`**: improved doc to explain intentional `lastIndexOf` ("outermost match") design.
- **`between`**: documented special case where empty `end` returns the tail from `start`.
- **`takeSafe(0)`**: documented that `count == 0` returns the original list (unlike `take(0)`).
- **`weekOfYear`** / **`weekNumber()`**: documented ISO 8601 edge cases at year boundaries.
- **`num.length()`**: documented scientific notation behavior for values ≥ 1e21.
- **`pluralize`**: removed `length == 1` guard that incorrectly skipped single-character strings.
- **`forceBetween`**: corrected misleading dartdoc ("NOT greater than" → correctly describes clamping).
- **`truncateWithEllipsisPreserveWords`**: fixed grapheme-unsafe fallback that could split multi-codepoint emoji; now uses `characters.take()` for the search window.
- **`toMapStringDynamic`**: documented silent key collision behavior when `ensureUniqueKey: false`.
- **`timeToEmoji`**: boundary was `>` instead of `>=` — 7:00am showed moon emoji instead of sun.

### Internal

**Refactoring**

- Extracted magic numbers into named constants across codebase (date/time, numeric, string, HTML, UUID); 50+ constants in `date_constants.dart`, `date_time_range_utils.dart`, `date_time_utils.dart`, `time_emoji_utils.dart`, `double_extensions.dart`, `hex_utils.dart`, `html_utils.dart`, `int_extensions.dart`, `int_string_extensions.dart`, `int_utils.dart`, `string_search_extensions.dart`, `string_utils.dart`, `uuid_utils.dart`; resolved `no_magic_number` lint violations.

**Lint**

- `DateTimeUtils.tomorrow()`: Removed nullable type from `minute` and `second` parameters to fix `avoid_nullable_parameters_with_default_values` lint warnings.

**Tests**

- 3,022 tests passing (added ~40 new tests covering all fixed bugs)
- Fixed 8 pre-existing tests with incorrect expectations or wrong test names
- Removed duplicate test cases in `date_time_range_utils_test.dart`


---

## [1.0.5] - 2026-01-08

We rewrote the README with before/after examples and real-world use cases so it’s easier to see what the library does and whether it fits your project.
[log](https://saropa.com/developers/saropa-dart-utils/changelog/1.x/#v1-0-5)

### Internal

**Documentation**

- Rewrote README with compelling production-proven messaging
- Added before/after code comparison table
- Added real-world use cases section
- Improved About section with library origin story


---

## [1.0.4] - 2026-01-08

We fixed a flaky date/time test that sometimes failed in CI. Your test runs should be more reliable now.
[log](https://saropa.com/developers/saropa-dart-utils/changelog/1.x/#v1-0-4)

### Internal

**Tests**

- Fix flaky DateTime test race condition in CI


---

## [1.0.3] - 2026-01-07

We updated the GitHub Actions publish workflow to use OIDC authentication. Publishing to pub.dev works with the current GitHub setup again.
[log](https://saropa.com/developers/saropa-dart-utils/changelog/1.x/#v1-0-3)

### Internal

**Build/tooling**

- Fix GitHub Actions publish workflow for OIDC authentication


---

## [1.0.2] - 2026-01-07

We added a banner to the README so the project is easier to spot at a glance.
[log](https://saropa.com/developers/saropa-dart-utils/changelog/1.x/#v1-0-2)

### Internal

**Documentation**

- Added a banner to README.md


---

## [1.0.0] - 2026-01-07

First stable 1.0: we switched to the MIT license for broader use, turned on the full saropa_lints tier for quality, and added README badges so you can see pub points, method count, and coverage at a glance.
[log](https://saropa.com/developers/saropa-dart-utils/changelog/1.x/#v1-0-0)

### Changed

- Migrated from GPL v3 to MIT license for broader adoption

### Internal

**Lint**

- Upgraded saropa_lints from `recommended` to `insanity` tier (all 500+ rules enabled)

**Documentation**

- Pub points badge (dynamic from pub.dev)
- Methods count badge (480+ methods)
- Coverage badge (100%)
- Organized badge assets into `assets/badges/` folder


---

## [0.5.12] - 2026-01-05

We switched to the saropa_lints package and custom_lint, and trimmed the analysis config from 255 lines to 69. You get the same level of checking with less to maintain.
[log](https://saropa.com/developers/saropa-dart-utils/changelog/0.x/#v0-5-12)

### Internal

**Build/tooling**

- Replaced manually flattened lint rules with `saropa_lints: ^1.1.12`
- Added `custom_lint: ^0.8.0` for custom lint rule support
- Configured `recommended` tier (~150 rules)
- Simplified `analysis_options.yaml` from 255 lines to 69 lines
- Removed manually flattened flutter_lints/recommended/core rules


---

## [0.5.11]

We added utilities for Base64 compression, UUID validation and formatting, HTML unescape and plain text, and double formatting (percentages, precision, clamping). All of it is covered by 103 new tests.
[log](https://saropa.com/developers/saropa-dart-utils/changelog/0.x/#v0-5-11)

### Added

- `Base64Utils` - Text compression and decompression (`compressText`, `decompressText`)
- `UuidUtils` - UUID validation and manipulation (`isUUID`, `addHyphens`, `removeHyphens`)
- `HtmlUtils` - HTML text processing (`unescape`, `removeHtmlTags`, `toPlainText`)
- `DoubleExtensions` - Double formatting (`hasDecimals`, `toPercentage`, `formatDouble`, `forceBetween`, `toPrecision`, `formatPrecision`)

### Internal

**Tests**

- 103 test cases covering all new utilities


---

## [0.5.10] - 2025-12-11

We extended the publish script with version and branch parameters, dry-run validation, and checks for working tree and remote sync. Releases are safer and easier to script from CI.
[log](https://saropa.com/developers/saropa-dart-utils/changelog/0.x/#v0-5-10)

### Internal

**Build/tooling**

- `-Version` parameter for CI/CD automation in publish script
- `-Branch` parameter to specify target branch
- Pre-publish validation step (`flutter pub publish --dry-run`)
- `flutter analyze` step before publishing
- Working tree status check with user confirmation
- Remote sync check to prevent publishing when behind remote
- Early CHANGELOG version validation
- Step numbering in publish script (was skipping from 4 to 6)
- `ErrorActionPreference` issue with try/catch for GitHub release check
- Dynamic package name and repo URL extraction from pubspec.yaml and git remote
- Excluded example folder from parent analysis


---

## [0.5.9] - 2025-11-25

We added an `allowEmpty` option to JSON validation and made string methods (substring, truncate, lastChars) use grapheme clusters so emoji and Unicode behave correctly. **Note:** indices are now grapheme-based—a breaking change if you relied on code-unit positions.
[log](https://saropa.com/developers/saropa-dart-utils/changelog/0.x/#v0-5-9)

### Added

- `isJson`: `allowEmpty` parameter to optionally treat `{}` as valid JSON

### Changed

- `substringSafe`: Now uses `characters.getRange()` for proper UTF-16/emoji support
- `truncateWithEllipsis`: Uses grapheme cluster length for accurate emoji handling
- `truncateWithEllipsisPreserveWords`: Uses grapheme cluster length
- `lastChars`: Uses grapheme cluster length
- **Breaking**: Indices now refer to grapheme clusters, not code units

### Fixed

- `MakeListExtensions`: Changed extension from `T` to `T?` for nullable types

### Removed

- `UniqueListExtensionsUniqueBy`: Removed unused `propertyComparer` generic parameter

### Internal

**Tests**

- 16 test cases for `JsonUtils.isJson`

**Documentation**

- `getUtcTimeFromLocal`: Fixed incorrect documentation
- `getNthWeekdayOfMonthInYear`: Removed stale parameter references from docs


---

## [0.5.8] - 2025-11-25

We made the publish script handle git tags and GitHub releases idempotently. You can re-run it after a partial run without it failing.
[log](https://saropa.com/developers/saropa-dart-utils/changelog/0.x/#v0-5-8)

### Internal

**Build/tooling**

- `publish_pub_dev.ps1`: Added idempotent handling for git tags
- `publish_pub_dev.ps1`: Added idempotent handling for GitHub releases
- Prevents script failures when re-running after partial completion


---

## [0.5.7] - 2025-11-25

We fixed string extraction (curly braces, line breaks), made word removal Unicode-aware, and improved the grammar and article rules. Text handling should be more accurate now.
[log](https://saropa.com/developers/saropa-dart-utils/changelog/0.x/#v0-5-7)

### Fixed

- `extractCurlyBraces`: Switched to non-greedy matching for correct extraction order
- `removeSingleCharacterWords`: Made Unicode-aware for single-letter words beyond ASCII
- `replaceLineBreaks`: Improved deduplication for arbitrary replacement strings
- `grammarArticle`: Enhanced heuristics for silent 'h', "you"-sound words, and `one-` prefixes
- `possess`: Trims input before applying trailing 's' rules

### Internal

**Changed**

- `repeat`: Optimized concatenation with `StringBuffer`
- `lettersOnly`/`lowerCaseLettersOnly`: Simplified to regex-based ASCII filters


---

## [0.5.6]

We added URL/URI extensions so you can check HTTPS, add or get query parameters, and replace the host. Handy when building or validating links.
[log](https://saropa.com/developers/saropa-dart-utils/changelog/0.x/#v0-5-6)

### Added

- `UrlExtensions.isSecure` - Check if URI uses HTTPS scheme
- `UrlExtensions.addQueryParameter` - Add or update query parameters
- `UrlExtensions.hasQueryParameter` - Check if query parameter exists
- `UrlExtensions.getQueryParameter` - Get query parameter value
- `UrlExtensions.replaceHost` - Create URI with different host

---

## [0.5.5] - 2025-11-25

A big release: JSON and map utilities, URL extensions, string extraction and search, date constants, and many new DateTime and string helpers. We added tests too—over 2,850 in total.
[log](https://saropa.com/developers/saropa-dart-utils/changelog/0.x/#v0-5-5)

### Added

- `JsonUtils` - JSON parsing, type conversion, and validation
- `MapExtensions` - Map manipulation utilities
- `UrlExtensions` - URI manipulation (`removeQuery`, `fileName`, `isValidUrl`, `isValidHttpUrl`, `tryParse`)
- `StringBetweenExtensions` - Content extraction (`between`, `betweenLast`, `removeBetween`, etc.)
- `StringCharacterExtensions` - Character operations (`splitByCharacterCount`, `charAtOrNull`)
- `StringSearchExtensions` - Search utilities (`containsAnyIgnoreCase`, `indexOfAll`, `lastIndexOfPattern`)
- `MonthUtils`, `WeekdayUtils`, `SerialDateUtils` - Date constant lookups
- DateTime extensions: `mostRecentSunday`, `mostRecentWeekday`, `dayOfYear`, `weekOfYear`, `numOfWeeks`, `weekNumber`, `toSerialString`, `toSerialStringDay`
- String extensions: `removeSingleCharacterWords`, `removeLeadingAndTrailing`, `firstWord`, `secondWord`, `endsWithAny`, `endsWithPunctuation`, `isAny`, `extractCurlyBraces`, `obscureText`, `hasInvalidUnicode`, `isVowel`, `hasAnyDigits`
- Iterable/Num extensions: `randomElement`, `containsAll`, `toDoubleOrNull`, `toIntOrNull`
- `DateTimeUtils.isValidDateParts` - Comprehensive date part validation
- `convertDaysToYearsAndMonths` - `includeRemainingDays` option

### Internal

**Tests**

- 2850 tests (all passing)


---

## [0.5.4]

We fixed range and date logic (inclusive boundaries, year boundaries), list comparison, hex overflow, and string truncation. Added 110 tests so the fixes stay solid.
[log](https://saropa.com/developers/saropa-dart-utils/changelog/0.x/#v0-5-4)

### Fixed

- `isBetweenRange`: Properly forwards `inclusive` parameter
- `isAnnualDateInRange`: Correctly handles date ranges spanning year boundaries
- `isNthDayOfMonthInRange`: Cross-year range validation
- `inRange` and `isNowInRange`: Default to inclusive boundary semantics
- `equalsIgnoringOrder`: Correctly compares duplicate counts
- `hexToInt`: Case-sensitive overflow check
- `toUpperLatinOnly`: O(n²) → O(n) using StringBuffer
- `upperCaseLettersOnly`: O(n²) → O(n) using StringBuffer
- `truncateWithEllipsisPreserveWords`: Returns truncated content when first word exceeds cutoff
- `containsIgnoreCase`: Empty string is contained in any string
- `convertDaysToYearsAndMonths`: Improved precision using average days

### Internal

**Tests**

- 110 new test cases for algorithm fixes


---

## [0.5.3] - 2025-11-12

We tuned regex usage in string utils and improved the docs for the random and list helpers. A small polish release.
[log](https://saropa.com/developers/saropa-dart-utils/changelog/0.x/#v0-5-3)

### Changed

- Enhanced `string_utils.dart` to optimize final regex usages

### Internal

**Documentation**

- Improved documentation for `CommonRandom` and list generation


---

## [0.5.2] - 2025-08-19

We renamed the string extension type to `StringExtensions` for consistency. Behavior is unchanged; only the type name is different.
[log](https://saropa.com/developers/saropa-dart-utils/changelog/0.x/#v0-5-2)

### Changed

- Renamed `StringFormattingAndWrappingExtensions` to `StringExtensions`

---

## [0.5.1] - 2025-08-19

We merged all string extension methods into one file and added a full test suite. Imports and structure are simpler.
[log](https://saropa.com/developers/saropa-dart-utils/changelog/0.x/#v0-5-1)

### Internal

**Refactoring**

- Merged all string extension methods into `lib/string/string_extensions.dart`
- Updated imports across dependent files
- Removed redundant string extension files and old test files

**Tests**

- Comprehensive test suite for `string_extensions.dart`


---

## [0.5.0] - 2025-08-19

We added extensions for numbers (e.g. clamping), lists (order-agnostic comparison), and strings (safer number parsing), and refactored names and tests for consistency.
[log](https://saropa.com/developers/saropa-dart-utils/changelog/0.x/#v0-5-0)

### Added

- Extension methods for numbers, lists, and strings (`forceBetween`, order-agnostic list comparison, safer string number parsing)

### Changed

- Refactored extension names for consistency

### Internal

**Tests**

- Test files for new extensions
- Updated test imports and structures


---

## [0.4.4] - 2025-08-18

We split the string code into smaller files and added unique-list and number-range utilities. The layout is clearer and you get a few new helpers.
[log](https://saropa.com/developers/saropa-dart-utils/changelog/0.x/#v0-4-4)

### Added

- Unique lists and number ranges utilities

### Internal

**Refactoring**

- Split large string file into smaller, specific files

**Tests**

- Updated tests and imports for new file structure

**Build/tooling**

- Improved code analysis settings


---

## [0.4.3] - 2025-02-24

We added framework-style extensions for primitives (num, string, etc.), set line length to 100, and removed the VGV spelling lists.
[log](https://saropa.com/developers/saropa-dart-utils/changelog/0.x/#v0-4-3)

### Added

- Framework extensions for primitives (num, string, etc.)

### Internal

**Build/tooling**

- Line length to 100
- Removed VGV's spelling lists


---

## [0.4.2] - 2025-02-24

A small maintenance release: minor improvements and fixes.
[log](https://saropa.com/developers/saropa-dart-utils/changelog/0.x/#v0-4-2)

### Internal

**Changed**

- Minor improvements and fixes


---

## [0.4.1] - 2025-02-13

Another small maintenance release: minor improvements and fixes.
[log](https://saropa.com/developers/saropa-dart-utils/changelog/0.x/#v0-4-1)

### Internal

**Changed**

- Minor improvements and fixes


---

## [0.4.0] - 2025-02-13

We did a major refactor of the library structure and APIs to set things up for the extensions and utilities that followed.
[log](https://saropa.com/developers/saropa-dart-utils/changelog/0.x/#v0-4-0)

### Internal

**Changed**

- Major refactoring release


---

## [0.3.18] - 2025-01-07

We added DateTime and DateTimeRange utilities and brought in jiffy/intl for date formatting. Date handling works well out of the box now.
[log](https://saropa.com/developers/saropa-dart-utils/changelog/0.x/#v0-3-18)

### Added

- `DateTimeRange` utils
- `DateTime` utils
- Dependency to jiffy and intl for date processing

### Internal

**Build/tooling**

- Unused flutter code detection script logs warnings to file


---

## [0.3.17] - 2025-01-07

A small maintenance release: minor improvements.
[log](https://saropa.com/developers/saropa-dart-utils/changelog/0.x/#v0-3-17)

### Internal

**Changed**

- Minor improvements


---

## [0.3.16] - 2025-01-07

Another small maintenance release: minor improvements.
[log](https://saropa.com/developers/saropa-dart-utils/changelog/0.x/#v0-3-16)

### Internal

**Changed**

- Minor improvements


---

## [0.3.15] - 2025-01-03

Another small maintenance release: minor improvements.
[log](https://saropa.com/developers/saropa-dart-utils/changelog/0.x/#v0-3-15)

### Internal

**Changed**

- Minor improvements


---

## [0.3.13]

We added a script to detect unused Flutter code and updated the Code of Conduct (logo, examples, survey). We also renamed the doc folder to docs and removed Codecov.
[log](https://saropa.com/developers/saropa-dart-utils/changelog/0.x/#v0-3-13)

### Internal

**Build/tooling**

- Unused flutter code detection script
- Removed Codecov integration

**Documentation**

- TED talks video library to Code of Conduct
- H.O.N.E.S.T.I. acronym wording in Code of Conduct
- Code of Conduct with Saropa logo, examples, survey, and exercise
- Link to Code of Conduct in README.md
- Renamed `doc` folder to `docs`


---

## [0.2.3]

We added CommonRandom for reproducible randomness, a Code of Conduct for contributors, and development helper scripts. The project is easier to work on and expectations are clearer.
[log](https://saropa.com/developers/saropa-dart-utils/changelog/0.x/#v0-2-3)

### Added

- `CommonRandom` class as drop-in replacement for `math.Random()`

### Internal

**Build/tooling**

- Development helper scripts

**Documentation**

- Code of Conduct for Saropa contributors
- Updated changelog


---

## [0.2.1]

We moved the list extensions onto Iterable so they work with any iterable, not just lists. The API is more flexible.
[log](https://saropa.com/developers/saropa-dart-utils/changelog/0.x/#v0-2-1)

### Changed

- Migrated `List` extensions to `Iterable`

---

## [0.2.0]

We added enum helpers (byNameTry, sortedEnumValues) and list extensions (smallest, biggest, most/least occurrences), and bumped the SDK and collections dependency.
[log](https://saropa.com/developers/saropa-dart-utils/changelog/0.x/#v0-2-0)

### Added

- `Enum` methods: `byNameTry` and `sortedEnumValues`
- List extensions for smallest, biggest, most, and least occurrences

### Changed

- Bumped SDK requirements (sdk: ">=3.4.3 <4.0.0", flutter: ">=3.24.0")
- Added collections package dependency

---

## [0.1.0]

We renamed nullable string utils to extensions and deprecated a few functions we plan to remove. Cleanup to make the API clearer.
[log](https://saropa.com/developers/saropa-dart-utils/changelog/0.x/#v0-1-0)

### Deprecated

- Several functions in preparation for removal

### Internal

**Refactoring**

- Renamed `string_nullable_utils.dart` to `string_nullable_extensions.dart`


---

## [0.0.11]

We added date constants and ordinal/GCD/countDigits helpers, fixed removeStart when the search is empty, and removed the deprecated string-nullable functions.
[log](https://saropa.com/developers/saropa-dart-utils/changelog/0.x/#v0-0-11)

### Added

- `DateConstants.unixEpochDate`
- `DateConstantExtensions.isUnixEpochDate`
- `DateConstantExtensions.isUnixEpochDateTime`
- `IntStringExtensions.ordinal`
- `StringUtils.getNthLatinLetterLower`
- `StringUtils.getNthLatinLetterUpper`
- `IntUtils.findGreatestCommonDenominator`
- `IntExtensions.countDigits`

### Fixed

- `StringExtensions.removeStart` returns input when search param is empty

### Removed

- Deprecated functions in `StringNullableExtensions`

---

## [0.0.10]

We made removeStart accept a nullable search parameter so it’s easier to use in nullable contexts.
[log](https://saropa.com/developers/saropa-dart-utils/changelog/0.x/#v0-0-10)

### Changed

- `removeStart` parameter changed to nullable

---

## [0.0.9]

We added an optional trimFirst parameter to removeStart so you can trim the result. A small string API improvement.
[log](https://saropa.com/developers/saropa-dart-utils/changelog/0.x/#v0-0-9)

### Added

- `trimFirst` parameter to `StringExtensions.removeStart`

---

## [0.0.8]

We added an optional trimFirst parameter to nullIfEmpty so you have finer control over empty and whitespace handling.
[log](https://saropa.com/developers/saropa-dart-utils/changelog/0.x/#v0-0-8)

### Added

- `trimFirst` parameter to `StringExtensions.nullIfEmpty`

---

## [0.0.7]

We renamed the strings folder to singular and deprecated the nullable string extensions. Naming and API cleanup.
[log](https://saropa.com/developers/saropa-dart-utils/changelog/0.x/#v0-0-7)

### Deprecated

- Nullable string extensions

### Internal

**Refactoring**

- Renamed strings folder to singular


---

## [0.0.6]

We added swipe gesture properties for use in gesture-aware UIs. The groundwork for swipe handling.
[log](https://saropa.com/developers/saropa-dart-utils/changelog/0.x/#v0-0-6)

### Added

- Swipe gesture properties

---

## [0.0.5]

We documented all methods, added example app usage and README examples, and extended the string extensions. The library should be easier to discover and use.
[log](https://saropa.com/developers/saropa-dart-utils/changelog/0.x/#v0-0-5)

### Added

- String extension methods

### Internal

**Documentation**

- Documentation for all methods
- Code usage in Example App
- Code usage in README.md


---

## [0.0.4]

We added an example app, GitHub Actions, and contribution templates (PR, issue, contributing guide). The project is ready for others to contribute.
[log](https://saropa.com/developers/saropa-dart-utils/changelog/0.x/#v0-0-4)

### Added

- Example App

### Internal

**Build/tooling**

- GitHub Actions setup
- Pull request template
- Issue template
- Contributing guide


---

## [0.0.3]

We added a random enum selection helper for when you need a random value from an enum.
[log](https://saropa.com/developers/saropa-dart-utils/changelog/0.x/#v0-0-3)

### Added

- Random enum method

---

## [0.0.2]

We added string-to-bool conversion methods so you can parse "true"/"false" and similar strings safely.
[log](https://saropa.com/developers/saropa-dart-utils/changelog/0.x/#v0-0-2)

### Added

- String to bool conversion methods

---

## [0.0.1] - 2024-06-27

First release. We included bool list methods to get started.
[log](https://saropa.com/developers/saropa-dart-utils/changelog/0.x/#v0-0-1)

### Added

- Initial release with bool list methods

---

```plain

      Made by Saropa. All rights reserved.
```
