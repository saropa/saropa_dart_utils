# Util gaps found by the dogfood run (upstream candidates for saropa_dart_utils)

Source: 15 real codebases (10 apps, 5 packages; see `DOGFOOD.md`). Counts are `grep -E` hits over non-test, non-generated `.dart`
files of those corpora (regex given per section; hand-checked samples, not AST counts). Nothing here was added to `lib/`.
Rules for these idioms are intentionally absent from the catalog until the util exists (a rule needs a real target).

Conventions read before writing the proposals (`lib/string/string_analysis_extensions.dart`, `lib/num/num_more_extensions.dart`,
`lib/iterable/iterable_first_last_extensions.dart`, `test/string/string_analysis_extensions_test.dart`): one `extension` per
file named `<Type><Topic>Extensions`, explicit types (no `var`), `@useResult` on pure methods, a `/// Audited: <date>` trailer
added by the maintainers at review, doc comments with an `Example:` block, tests as `group('name', () { test('should ...', ...) })`
with `flutter_test` and one import of the file under test.

## Ranking (frequency x ease; ease 3 = one-liner, 2 = small, 1 = design needed)

| rank | util | corpus hits | ease | note |
|---|---|---|---|---|
| 1 | `String.isBlank` / `isNotBlank` | 77 | 3 | `.trim().isEmpty` / `.trim().isNotEmpty` |
| 2 | `startsWithIgnoreCase` / `endsWithIgnoreCase` | 18 | 3 | `toLowerCase().startsWith(...)` |
| 3 | `startsWithAnyOf` / `endsWithAnyOf` / `containsAnyOf` (String) | 18 | 3 | existing `endsWithAny` only tests the LAST CHARACTER |
| 4 | `associateBy` / `associateWith` / `toMapBy` | ~108 loops, 33 trivially element-keyed | 2 | biggest raw volume, needs naming care |
| 5 | `num?.orZero` | 433 | 3 | highest count but lowest value: `x ?? 0` is already shorter |
| 6 | `firstWhereOrNull` (re-export or own) | 12 | 3 | `firstWhereOrElse` cannot return null for non-null `T` |
| 7 | `DateTime.daysBetween` (calendar days) | 9 (+7 other units) | 2 | DST-correct, unlike `difference().inDays` |

## 1. `String.isBlank` / `isNotBlank` (77)

Regex `\.trim\(\)\.isEmpty` (50) and `\.trim\(\)\.isNotEmpty` (27). Examples:
`AppFlowy .../settings_workspace_view.dart:1040` `if (value.trim().isEmpty)`, `AppFlowy .../select_option_text_field.dart:185`,
`Butterfly app/lib/api/save.dart:30` `if (pattern.trim().isEmpty) return null;`, `Butterfly app/lib/services/onenote.dart:305`.
Nullable twin: `displayName?.trim().isNotEmpty ?? false` (`Butterfly api/file_system.dart:126`, 1 hit).
- Where: `lib/string/string_analysis_extensions.dart` (`StringAnalysisExtensions`), nullable getter in the `String?` extension of the same area.
- Signature: `bool get isBlank => trim().isEmpty;` `bool get isNotBlank => trim().isNotEmpty;` on `String`; on `String?`: `bool get isNullOrBlank => this == null || this!.trim().isEmpty;`
- Edge cases: Unicode whitespace (`trim` uses Dart's whitespace set, document it), non-breaking space ` ` is trimmed by Dart.
  Null promotion: a `String?` getter does not promote (same trap as `isNotListNullOrEmpty`); document, prefer the non-null form.
- Test stub:
```dart
group('isBlank', () {
  test('should be true for empty and whitespace-only strings', () { expect(''.isBlank, isTrue); expect(' \t\n'.isBlank, isTrue); });
  test('should be false when any visible character is present', () { expect(' a '.isBlank, isFalse); });
  test('should treat a non-breaking space as whitespace', () { expect(' '.isBlank, isTrue); });
});
```

## 2. `startsWithIgnoreCase` / `endsWithIgnoreCase` (14 + 4)

Regex `toLowerCase\(\)\.startsWith\(` (14), `toLowerCase\(\)\.endsWith\(` (4). Examples:
`AppFlowy packages/flowy_svg/lib/src/flowy_svg.dart:136` `!path.toLowerCase().startsWith('assets/')`, `:140` `.endsWith('.svg')`,
`Butterfly app/lib/services/asset.dart:61` `path.toLowerCase().endsWith('.svg')`, `Butterfly app/lib/services/import.dart:1516` `.endsWith('.bfly')`,
`AppFlowy .../mobile_inline_actions_handler.dart:20` `search.toLowerCase().startsWith(key)`.
- Where: `lib/string/string_analysis_extensions.dart`, next to `containsIgnoreCase`.
- Signature: `bool startsWithIgnoreCase(String? prefix)`, `bool endsWithIgnoreCase(String? suffix)`; null or empty argument: `false` for null (matches `containsIgnoreCase(null)`), `true` for empty (matches `startsWith('')`). Doc: "case-insensitive via `toLowerCase`, so locale-specific folds (Turkish dotless i) are not applied".
- Edge cases: Unicode length change on lowercasing (`'İ'.toLowerCase()` is 2 code units; compare lowered strings, never index into the original).
- Rule once added: `$1.toLowerCase().startsWith($2.toLowerCase())` and the literal form `$1.toLowerCase().startsWith('lit')` (only when the literal is already lower case).
- Test stub:
```dart
group('startsWithIgnoreCase', () {
  test('should ignore case of both sides', () { expect('Assets/x.png'.startsWithIgnoreCase('assets/'), isTrue); });
  test('should be false for null prefix', () { expect('abc'.startsWithIgnoreCase(null), isFalse); });
  test('should be true for an empty prefix', () { expect('abc'.startsWithIgnoreCase(''), isTrue); });
  test('should be false when only a middle part matches', () { expect('xabc'.startsWithIgnoreCase('abc'), isFalse); });
});
```

## 3. `startsWithAnyOf` / `endsWithAnyOf` / `containsAnyOf` for String (5 + 5 + 8)

Regex `startsWith\([^)]*\) \|\| x.startsWith\(` etc. Examples:
`aves lib/utils/android_file_utils.dart:91` `path.startsWith(dcimPath) && (path.endsWith('${separator}Camera') || path.endsWith('${separator}100ANDRO'))`, `:93`,
`rustdesk flutter/lib/models/cm_file_model.dart:124` `suffix.startsWith('/') || suffix.startsWith('\\')`,
`rustdesk flutter/lib/models/model.dart:1137` `text.contains("10054") || text.contains("104")`, `Butterfly app/lib/api/save.dart:23` `resolved.contains('{date:') || resolved.contains('{time:')`.
Trap found while checking the library: the existing `StringAnalysisExtensions.endsWithAny(List<String>)` compares only the LAST
CHARACTER (`find.any((e) => e == lastChar)`), so it is NOT a drop-in for multi-character suffixes. Do not widen it silently; add new names.
- Where: `lib/string/string_analysis_extensions.dart`.
- Signatures: `bool startsWithAnyOf(Iterable<String> prefixes)`, `bool endsWithAnyOf(Iterable<String> suffixes)`, `bool containsAnyOf(Iterable<String> parts)`; empty iterable is `false` (`any` semantics); an empty string element matches (consistent with `startsWith('')`).
- Test stub:
```dart
group('endsWithAnyOf', () {
  test('should match multi-character suffixes', () { expect('a/Camera'.endsWithAnyOf(<String>['/Camera', '/100ANDRO']), isTrue); });
  test('should be false for an empty iterable', () { expect('abc'.endsWithAnyOf(<String>[]), isFalse); });
  test('should not match a suffix inside the string', () { expect('Camera/x'.endsWithAnyOf(<String>['/Camera']), isFalse); });
});
```

## 4. `associateBy` / `associateWith` / `toMapBy` (loops ~108; 33 element-keyed)

Regex: map-building loop bodies `m[key] = value;` (doc count 108 loops); element-keyed `m[x.id] = x;` 19 and `m[x.k] = x.v;` 14. Examples:
`AppFlowy .../command_palette_bloc.dart:108` `cachedViews[view.id] = view;`, `AppFlowy .../inline_page_reference.dart:217` `pageMemorizer[view.id] = view;`,
`AppFlowy .../calculations_bloc.dart:145` `calculationMap[calculation.fieldId] = ...`, `Butterfly app/lib/services/pointer_shortcuts.dart:87` `_repeatedDownPositions[event.pointer] = event.localPosition;`,
`Butterfly app/lib/services/import.dart:149` `Map.fromEntries(...)` over archive files.
- Where: `lib/iterable/iterable_group_by_extensions.dart` (group-by siblings), `extension IterableAssociateExtensions<T> on Iterable<T>`.
- Signatures: `Map<K, T> associateBy<K>(K Function(T) keyOf)` (last element wins, document it), `Map<T, V> associateWith<V>(V Function(T) valueOf)`, `Map<K, V> toMapBy<K, V>(K Function(T) keyOf, V Function(T) valueOf)`.
- Edge cases: duplicate keys (last wins, unlike `groupBy`), insertion order preserved (LinkedHashMap), null keys allowed only when `K` is nullable.
- Test stub:
```dart
group('associateBy', () {
  test('should key each element by the selector', () { expect(<String>['a', 'bb'].associateBy((String s) => s.length), <int, String>{1: 'a', 2: 'bb'}); });
  test('should keep the last element on key collision', () { expect(<String>['a', 'b'].associateBy((String s) => s.length), <int, String>{1: 'b'}); });
  test('should return an empty map for an empty iterable', () { expect(<String>[].associateBy((String s) => s), isEmpty); });
});
```

## 5. `num?.orZero` (403 int `?? 0`, 30 `?? 0.0`)

Examples: `AppFlowy .../appflowy_network_image.dart:226` `_values[url] ?? 0`, `AppFlowy lib/util/time.dart:28` `res += minutes ?? 0;`, `AppFlowy .../base_styled_button.dart:126`.
Honest value: low. `x ?? 0` is shorter than `x.orZero`; it only pays off after a long `?.` chain where the default would be easy to lose. Rank it last
in effort even though the count is highest; if added, put it where `isNotNullOrZero` lives (`lib/num/num_extensions.dart`, `NumberNullableExtensions on num?`) with typed twins
(`int get orZero` on `int?`, `double get orZero` on `double?`) so the result type is not widened to `num`.
- Test stub: `expect((null as int?).orZero, 0); expect((5 as int?).orZero, 5); expect((null as double?).orZero, 0.0);`

## 6. `firstWhereOrNull` (9 `.where(p).firstOrNull`, 3 `.where(p).first`)

Examples: `AppFlowy .../reminder_bloc.dart:56` `state.allReminders.where((e) => e.id == reminderId).firstOrNull != null`,
`Butterfly app/lib/helpers/presentation.dart:37` `slides.where((frame) => frame > fromFrame).firstOrNull`, `Butterfly app/lib/services/batch_export.dart:106`.
`firstWhereOrElse(predicate, T orElse)` cannot express "none" when `T` is non-null, and `package:collection` already defines `firstWhereOrNull` (the library
itself imports it, e.g. `lib/enum/enum_iterable_extensions.dart:64`), so the cheapest fix is a documented re-export in
`lib/iterable/iterable_first_last_extensions.dart` (`export 'package:collection/collection.dart' show IterableExtension;`) rather than a second implementation.
- Test stub: `expect(<int>[1, 2, 3].firstWhereOrNull((int e) => e > 5), isNull);`

## 7. `DateTime.daysBetween` (9 `difference(..).inDays`, 7 hours/minutes/seconds)

Examples: `AppFlowy .../favorite_menu_bloc.dart:88` `now.difference(date).inDays`, `AppFlowy .../notification_tab.dart:49` `dateTimeNow.difference(scheduledAt).inDays < 1`,
`smooth-app .../product_image_helper.dart:13` `DateTime.now().difference(uploadedDate).inDays > 365`, `AppFlowy .../group_ext.dart:85`.
`difference().inDays` truncates 24h blocks, so across a DST change two midnights can be reported 0 days apart (the library already documents this in
`lib/datetime/date_time_calendar_extensions.dart:61`). Proposed: calendar-day difference on the date parts.
- Where: `lib/datetime/date_time_arithmetic_extensions.dart` (next to `getTimeDifferenceMs`).
- Signature: `int daysBetween(DateTime other)` = signed whole calendar days from `this` to `other` (`DateTime.utc(y, m, d)` difference, time of day ignored). Doc must say it is NOT `difference().inDays`.
- Edge cases: mixed UTC/local operands (normalise both to local dates first), DST days of 23/25 hours, negative result when `other` is earlier.
- Test stub:
```dart
group('daysBetween', () {
  test('should ignore the time of day', () { expect(DateTime(2024, 1, 1, 23).daysBetween(DateTime(2024, 1, 2, 1)), 1); });
  test('should be negative when other is earlier', () { expect(DateTime(2024, 1, 5).daysBetween(DateTime(2024, 1, 2)), -3); });
  test('should count a 23 hour DST day as one day', () { expect(DateTime(2024, 3, 10).daysBetween(DateTime(2024, 3, 11)), 1); });
});
```
