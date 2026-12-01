"""README code-card content: the single source of every snippet line.

Kept apart from the pipeline so that changing what a card shows never means
touching the code that runs and renders it.
"""

# Each step is ("setup", code) or ("call", expression). Calls get their real value printed.
CARDS = [
    {
        "slug": "string", "title": "String",
        "subtitle": "Emoji-safe truncation, privacy masking, cleanup",
        "steps": [
            ("call", "'👨‍👩‍👧‍👦🎉🚀✨'.truncateWithEllipsis(2)"),
            ("call", "'The quick brown fox'.truncateWithEllipsisPreserveWords(12)"),
            ("call", "'Crème Brûlée'.removeDiacritics()"),
            ("call", "'jane.doe@example.com'.redactEmail()"),
            ("call", "'+1 (555) 123-4567'.redactPhone()"),
            ("call", "'  too   many    spaces  '.compressSpaces()"),
            ("call", "'hour'.grammarArticle()"),
        ],
    },
    {
        "slug": "datetime", "title": "DateTime",
        "subtitle": "Calendar math that respects month ends, leap days, weekends",
        "steps": [
            ("call", "DateTime(2024, 1, 31).addMonths(1)"),
            ("call", "DateTime(2024, 2, 29).addYears(1)"),
            ("call", "DateTime(1990, 5, 15).calculateAgeFromNow(now: DateTime(2026, 5, 14))"),
            ("setup", "final friday = DateTime(2024, 3, 15);"),
            ("call", "addBusinessDays(friday, 3)"),
            ("call", "relativeTimeString(DateTime(2024, 3, 12), clock: friday)"),
            ("call", "DateTime(2024, 3, 22).dayOfMonthOrdinal()"),
        ],
    },
    {
        "slug": "list", "title": "List",
        "subtitle": "No RangeError, no null checks, no hand-rolled loops",
        "steps": [
            ("call", "[1, 2, 3].itemAt(10)"),
            ("call", "['🍎', '🍌', '🍎'].toUnique()"),
            ("call", "[1, null, 2, null, 1].toUnique()"),
            ("call", "[1, 2, 3].equalsIgnoringOrder([3, 2, 1])"),
            ("call", "['tea', 'coffee', 'coffee'].topOccurrence()"),
            ("call", "[1, 2, 3, 4].exclude([2, 4])"),
            ("setup", "List<int>? missing;"),
            ("call", "missing.isListNullOrEmpty"),
        ],
    },
    {
        "slug": "map", "title": "Map",
        "subtitle": "Safe nested access, deep merge, flatten, diff",
        "steps": [
            ("setup", "final json = <String, dynamic>{\n  'user': {'name': 'Zoë', 'theme': 'dark'},\n};"),
            ("call", "json.getGrandchildString('user', 'name')"),
            ("call", "getNested(json, ['user', 'age'], 0)"),
            ("call", "json.flattenKeys()"),
            ("call", "json.deepMerge({\n  'user': {'theme': 'light'},\n})"),
            ("call", "{'a': 1, 'b': 2, 'c': 3}.pick(['a', 'c'])"),
            ("setup", "// Returns a record: (added, removed, changed)"),
            ("call", "mapDiff({'a': 1, 'b': 2}, {'b': 3, 'c': 4})"),
        ],
    },
    {
        "slug": "number", "title": "Number",
        "subtitle": "Ordinals, compact formats, clamping, safe division",
        "steps": [
            ("call", "22.ordinal()"),
            ("call", "11.ordinal()"),
            ("call", "1500000.toCompactString()"),
            ("call", "parseCompactNumber('2.5M')"),
            ("call", "15.forceBetween(1, 10)"),
            ("call", "10.divideSafe(0)"),
            ("call", "0.1234.toPercentage(decimalPlaces: 1)"),
        ],
    },
    {
        "slug": "async", "title": "Async",
        "subtitle": "Retry, timeout, batching and memoization in one call",
        "steps": [
            ("setup", "var attempts = 0;"),
            ("call", "await retryWithBackoff(() async {\n  if (++attempts < 3) throw Exception('flaky network');\n  return 'ok on attempt $attempts';\n})"),
            ("call", "await timeoutWithFallback(\n  future: Future.delayed(const Duration(seconds: 1), () => 'live'),\n  timeout: const Duration(milliseconds: 50),\n  fallback: 'cached',\n)"),
            ("call", "await mapBatched(\n  [1, 2, 3, 4, 5],\n  (i) async => i * 10,\n  batchSize: 2,\n)"),
            ("setup", "var loads = 0;\nfinal loadConfig = memoizeFuture(() async => ++loads);"),
            ("call", "await loadConfig()"),
            ("call", "await loadConfig() // runs only once"),
        ],
    },
]
