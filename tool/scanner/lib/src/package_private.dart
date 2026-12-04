/// The one rule, within the scanner, for what is private in a scanned util
/// library.
///
/// The same rule is repeated where code cannot be shared with this package:
/// `catalogFiles` in `tool/gen_capabilities.dart` (root package) and the
/// unexported-files report in `scripts/modules/audit.py` (Python). Change all
/// three together.
///
/// Skipping `lib/src` is only safe while no public file under `lib/` exports or
/// includes as a `part` anything from it: such a declaration would be public yet
/// missing from every list. `test/catalog/package_private_test.dart` enforces
/// this on the util library.
library;

/// True when [libRelative], a path relative to `lib/` with either separator, is
/// under `lib/src`. Such files may be parsed, but their declarations must never
/// be offered to consumers, who may not import `package:<name>/src/...`.
bool isPackagePrivate(String libRelative) =>
    // The trailing separator keeps look-alikes such as `src_utils.dart` public.
    libRelative.replaceAll(r'\', '/').startsWith('src/');
