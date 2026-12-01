import '../models/user.dart';

/// In-memory user store.
class UserRepository {
  final List<User> _users = <User>[];
  final List<String> audit = <String>[];

  /// Adds a user and records who added it.
  void add(User user, String? actor) {
    _users.add(user);
    // DEMO: expect list.addNotNull
    if (actor != null) audit.add(actor);
  }

  /// Number of users with an email address.
  int countWithEmail() {
    // DEMO: expect iterable.countWhere
    return _users.where((u) => u.email != null).length;
  }

  /// True when nobody is called [name].
  bool nobodyNamed(String name) {
    // DEMO: expect iterable.none
    return !_users.any((u) => u.name == name);
  }

  /// All non-null nicknames.
  List<String?> nicknames() => _users.map((u) => u.nickname).toList();

  Iterable<String?> presentNicknames() {
    // DEMO: expect iterable.whereNotNull
    return nicknames().where((n) => n != null);
  }

  /// Last three users.
  List<User> newest() {
    // DEMO: expect iterable.takeLast
    return _users.sublist(_users.length - 3);
  }

  /// Suppressed on purpose: we want the explicit check here.
  User? lastUser() {
    // DEMO: suppressed
    // saropa_scan:ignore list.lastOrNull
    return _users.isNotEmpty ? _users.last : null;
  }

  /// Suppressed with a bare ignore (all rules) on the same line.
  // DEMO: suppressed
  String shout(String? raw) => raw ?? ''; // saropa_scan:ignore
}
