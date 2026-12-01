/// A user of the demo app.
class User {
  User({
    required this.id,
    required this.name,
    this.nickname,
    this.email,
    this.tags,
    required this.createdAt,
  });

  final int id;
  final String name;
  final String? nickname;
  final String? email;
  final List<String>? tags;
  final DateTime createdAt;

  /// Display name falls back to the real name.
  String get displayName {
    // DEMO: expect string.orEmpty
    final shown = nickname ?? '';
    return shown.length > 1 ? shown : name;
  }

  /// Tag list that is never null.
  List<String> get safeTags {
    // DEMO: expect list.orEmpty
    return tags ?? [];
  }

  /// True when the user was created on the same calendar day as [other].
  bool createdSameDayAs(DateTime other) {
    // DEMO: expect datetime.isSameDay
    return createdAt.year == other.year &&
        createdAt.month == other.month &&
        createdAt.day == other.day;
  }

  /// Last tag, if any.
  String? get lastTag {
    final list = safeTags;
    // DEMO: expect list.lastOrNull
    return list.isNotEmpty ? list.last : null;
  }

  @override
  String toString() => 'User($id, $name)';
}
