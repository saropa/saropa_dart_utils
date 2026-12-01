/// Custom containers whose members merely look like core collection members.
library;

/// A custom stack with its own isEmpty/last semantics.
class Stack {
  final List<String> _items = <String>[];

  bool get isEmpty => _items.isEmpty;
  bool get isNotEmpty => _items.isNotEmpty;
  String get last => _items.last;

  void push(String s) => _items.add(s);

  /// NEGATIVE: peeks the top of a custom Stack (last is not List.last).
  /// Textually this matches list.lastOrNull; a typed matcher should not flag it.
  static String? peekOrNull(Stack stack) {
    // DEMO: negative
    return stack.isNotEmpty ? stack.last : null;
  }
}
