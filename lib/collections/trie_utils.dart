/// Trie (prefix tree) with insert/delete/prefix search (roadmap #491).
library;

/// Simple trie for string keys: insert, delete, prefix search.
class TrieUtils {
  /// Creates an empty trie.
  /// Audited: 2026-06-12 11:26 EDT
  TrieUtils() : _root = _TrieNode();

  final _TrieNode _root;

  /// Inserts [key] into the trie; empty key is ignored.
  /// Audited: 2026-06-12 11:26 EDT
  void insert(String key) {
    if (key.isEmpty) return;
    _TrieNode node = _root;
    for (int i = 0; i < key.length; i++) {
      node = node.getOrCreateChild(key[i]);
    }
    node.isEnd = true;
  }

  /// True if [key] was inserted as a complete word (not merely a prefix).
  /// Audited: 2026-06-12 11:26 EDT
  bool search(String key) {
    final _TrieNode? node = _find(key);
    return node != null && node.isEnd;
  }

  /// True if some key has [prefix] as a prefix.
  /// Audited: 2026-06-12 11:26 EDT
  bool startsWith(String prefix) => _find(prefix) != null;

  /// Removes [key] from the trie if present.
  /// Audited: 2026-06-12 11:26 EDT
  void delete(String key) {
    if (key.isEmpty) return;
    _delete(_root, key, 0);
  }

  /// Unmarks [key] below [node] in place and prunes child nodes left with no
  /// children and no end mark.
  ///
  /// Returns void (it used to return a "prune me" bool the root caller had to
  /// ignore): each parent now checks its own child after the recursive call.
  /// Every leaf of a trie built by [insert] is an end node, so a child that is
  /// childless and unmarked can only be one this call just unmarked or emptied.
  void _delete(_TrieNode node, String key, int depth) {
    if (depth == key.length) {
      node.isEnd = false;
      return;
    }
    final String c = key[depth];
    final _TrieNode? child = node.getChild(c);
    // Key not present along this path: nothing to unmark or prune.
    if (child == null) return;
    _delete(child, key, depth + 1);
    // Prune the child once it no longer carries a key or leads to one.
    if (child.hasNoChildren && !child.isEnd) node.removeChild(c);
  }

  _TrieNode? _find(String s) {
    _TrieNode? node = _root;
    for (int i = 0; i < s.length; i++) {
      if (node == null) return null;
      node = node.getChild(s[i]);
    }
    return node;
  }

  /// All keys with prefix [prefix].
  /// Audited: 2026-06-12 11:26 EDT
  List<String> keysWithPrefix(String prefix) {
    final _TrieNode? start = _find(prefix);
    if (start == null) return <String>[];
    return _collect(start, prefix);
  }

  // Collection literal replaces the addAll accumulator: this node's own key
  // (when it ends one) followed by every key collected from its children.
  List<String> _collect(_TrieNode node, String path) => <String>[
    if (node.isEnd) path,
    for (final MapEntry<String, _TrieNode> e in node.childEntries)
      ..._collect(e.value, path + e.key),
  ];

  static const String _kToStringPrefix = 'TrieUtils()';

  @override
  String toString() => _kToStringPrefix;
}

class _TrieNode {
  final Map<String, _TrieNode> _children = <String, _TrieNode>{};
  bool _isEnd = false;

  bool get isEnd => _isEnd;

  /// Marks or unmarks this node as the end of a key. The parameter is named
  /// `value` per the setter naming convention (private class, no API change).
  set isEnd(bool value) => _isEnd = value;

  _TrieNode? getChild(String c) => _children[c];

  _TrieNode getOrCreateChild(String c) => _children.putIfAbsent(c, () => _TrieNode());

  void removeChild(String c) => _children.remove(c);

  bool get hasNoChildren => _children.isEmpty;

  Iterable<MapEntry<String, _TrieNode>> get childEntries => _children.entries;

  @override
  String toString() => '_TrieNode(isEnd: $_isEnd, children: ${_children.length})';
}
