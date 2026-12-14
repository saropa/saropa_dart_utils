/// Stub gzip implementation for platforms without `dart:io` (e.g., web).
///
/// Returns `null` since gzip is unavailable on these platforms.
library;

/// Gzip-encodes the given bytes. Returns `null` on unsupported platforms.
/// Audited: 2026-06-12 11:26 EDT
// The nullable signature must match gzip_codec_io.dart (conditional import); null tells callers gzip is unavailable.
// ignore: saropa_lints/function_always_returns_null -- the nullable return type is the shared contract with gzip_codec_io.dart (conditional import); null is the intentional 'gzip unavailable' signal that base64_utils.dart checks
List<int>? gzipEncode(List<int> _) => null;

/// Gzip-decodes the given bytes. Returns `null` on unsupported platforms.
/// Audited: 2026-06-12 11:26 EDT
// ignore: saropa_lints/function_always_returns_null -- the nullable return type is the shared contract with gzip_codec_io.dart (conditional import); null is the intentional 'gzip unavailable' signal that base64_utils.dart checks
List<int>? gzipDecode(List<int> _) => null;
