// Shared, lint-clean readers for decoded-JSON maps. One audited place for
// map-value access so call sites do not repeat raw `m['key'] as T` casts
// (flagged by saropa_lints `require_null_safe_json_access`).

/// Reads REQUIRED key [key] from [m] as [T].
///
/// Throws [FormatException] naming the key and the actual runtime type when the
/// key is absent or the value is not a [T]. This keeps deserialization
/// fail-fast (a malformed document must not silently yield defaults) while
/// giving a diagnosable message instead of a bare `TypeError`.
T jsonReq<T>(Map<dynamic, dynamic> m, String key) {
  // containsKey first: distinguishes "missing" from "present but null", so a
  // nullable T (e.g. String?) can still accept an explicit null value.
  if (!m.containsKey(key)) {
    throw FormatException('Missing required JSON key "$key"');
  }
  final Object? v = m[key];
  // `is T` (not `as T`) so the wrong-type path reports the key and type.
  if (v is T) return v;
  throw FormatException(
    'JSON key "$key" has type ${v.runtimeType}, expected $T',
  );
}

/// Reads OPTIONAL key [key] from [m] as [T], or null when the key is absent,
/// null, or holds a value of another type.
///
/// Use for fields with a sensible "not present" meaning; use [jsonReq] when the
/// field is mandatory.
T? jsonOpt<T>(Map<dynamic, dynamic> m, String key) {
  // Local binding so the type test promotes; no force-unwrap on the map read.
  final Object? v = m[key];
  if (v is T) return v;
  return null;
}
