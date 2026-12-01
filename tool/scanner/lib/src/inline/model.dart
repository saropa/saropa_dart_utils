/// Data model for the call-expanded ("inlined") hash level.
library;

/// One formal parameter (names only: types are irrelevant for hashing).
class ParamInfo {
  const ParamInfo(
    this.name, {
    this.named = false,
    this.required = true,
    this.defaultText,
  });
  final String name;
  final bool named;
  final bool required;
  final String? defaultText;
}

/// Where a function lives.
enum OwnerKind { top, classLike, extension }

/// One function or method with a block-normalised body.
class FnDef {
  FnDef({
    required this.id,
    required this.name,
    required this.file,
    required this.kind,
    required this.owner,
    required this.isStatic,
    required this.params,
    required this.bodyText,
    this.unsupported,
  });

  /// `file#Owner.name` (owner empty for top-level).
  final String id;
  final String name;
  final String file;
  final OwnerKind kind;
  final String? owner;
  final bool isStatic;
  final List<ParamInfo> params;

  /// Statements between the braces; `=> e` is rewritten to `return e;`.
  final String bodyText;

  /// Non-null when the member cannot be inlined/hashed (async, generator...).
  final String? unsupported;

  bool get isPrivate => name.startsWith('_');

  /// Extension instance member: needs an explicit receiver to be inlined.
  bool get needsReceiver => kind == OwnerKind.extension && !isStatic;

  @override
  String toString() => id;
}

/// One hash of a function at an expansion level.
class LevelHash {
  const LevelHash({
    required this.level,
    required this.exact,
    required this.struct,
    required this.tokens,
    required this.inlined,
    required this.caveats,
    required this.text,
  });

  /// 0 = body as written; k = callees inlined to depth k.
  final int level;
  final String exact;
  final String struct;
  final int tokens;

  /// Ids of callees that were spliced in.
  final List<String> inlined;

  /// Honest notes (evaluation order assumed, name-resolved only, ...).
  final List<String> caveats;

  /// Canonical source that was hashed (for diffs and tests).
  final String text;
}
