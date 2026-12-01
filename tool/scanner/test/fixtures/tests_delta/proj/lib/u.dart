/// Project helper that duplicates a saropa_dart_utils member (isNullOrEmpty), but trims.
bool blank(String? s) => s == null || s.trim().isEmpty;

/// Thin wrapper around [blank].
bool emptyName(String s) => blank(s);

/// Wrapper with branching (not thin).
String label(String s) => blank(s) ? 'none' : s;
