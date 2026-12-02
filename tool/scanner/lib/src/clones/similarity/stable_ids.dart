/// Stable cluster ids: shape (medoid hash) plus member-overlap matching
/// against the previous run (plan 06 section 6), so decisions persist.
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import '../../json_access.dart'; // jsonReq: fail-fast typed JSON reads
import '../clone_models.dart';

/// Id registry of the previous run.
class ClusterRegistry {
  ClusterRegistry(this.entries);

  /// id -> (shape, member keys)
  final Map<String, (String, Set<String>)> entries;

  static ClusterRegistry empty() =>
      ClusterRegistry(<String, (String, Set<String>)>{});

  Map<String, dynamic> toJson() => <String, dynamic>{
        'version': 1,
        'clusters': {
          for (final k in (entries.keys.toList()..sort()))
            k: <String, dynamic>{
              'shape': entries[k]!.$1,
              'members': (entries[k]!.$2.toList()..sort()),
            },
        },
      };

  static ClusterRegistry? load(String path) {
    try {
      final f = File(path);
      if (!f.existsSync()) return null;
      final j = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
      final out = <String, (String, Set<String>)>{};
      jsonReq<Map<String, dynamic>>(j, 'clusters').forEach((k, v) {
        final m = v as Map<String, dynamic>;
        out[k] = (
          jsonReq<String>(m, 'shape'),
          <String>{...jsonReq<List<dynamic>>(m, 'members').cast<String>()},
        );
      });
      return ClusterRegistry(out);
    } on Object {
      return null;
    }
  }

  void save(String path) {
    final f = File(path);
    f.parent.createSync(recursive: true);
    f.writeAsStringSync(const JsonEncoder.withIndent(' ').convert(toJson()));
  }
}

const String _b32 = 'abcdefghijklmnopqrstuvwxyz234567';

String _b32Of(String text, int len) {
  final bytes = sha1.convert(utf8.encode(text)).bytes;
  final sb = StringBuffer();
  var acc = 0, bits = 0;
  for (final b in bytes) {
    acc = (acc << 8) | b;
    bits += 8;
    while (bits >= 5 && sb.length < len) {
      sb.write(_b32[(acc >> (bits - 5)) & 31]);
      bits -= 5;
    }
    acc &= 0xff;
  }
  return sb.toString();
}

/// `(file, enclosing name, kind, body hash)`: survives line shifts and moves
/// within a file. Repeats inside one cluster get an ordinal.
List<String> memberKeys(CloneCluster c) {
  final seen = <String, int>{};
  final out = <String>[];
  for (final b in c.blocks) {
    final k = '${b.file}|${b.enclosingName ?? ''}|${b.kind.name}|'
        '${b.structHash.length >= 12 ? b.structHash.substring(0, 12) : b.structHash}';
    final n = seen[k] = (seen[k] ?? 0) + 1;
    out.add(n == 1 ? k : '$k#$n');
  }
  return out;
}

String shapeOf(CloneCluster c) {
  final b = c.blocks[c.medoidIndex.clamp(0, c.blocks.length - 1)];
  return b.structHash.length >= 16
      ? b.structHash.substring(0, 16)
      : b.structHash;
}

/// Sets [CloneCluster.stableId] on every cluster and returns the registry to
/// persist. Greedy and one-to-one: highest member overlap (Jaccard >= 0.5)
/// first; otherwise an unclaimed entry with the same shape; otherwise a new
/// id `c_` + base32(shape).
ClusterRegistry assignStableIds(
  List<CloneCluster> clusters,
  ClusterRegistry? previous,
) {
  final prev = previous?.entries ?? const <String, (String, Set<String>)>{};
  final keys = [for (final c in clusters) memberKeys(c).toSet()];
  final shapes = [for (final c in clusters) shapeOf(c)];
  final pairs = <(double, int, String)>[];
  for (var i = 0; i < clusters.length; i++) {
    for (final e in prev.entries) {
      final inter = keys[i].intersection(e.value.$2).length;
      if (inter == 0) {
        continue;
      }
      final j = inter / (keys[i].length + e.value.$2.length - inter);
      if (j >= 0.5) pairs.add((j, i, e.key));
    }
  }
  pairs.sort((a, b) {
    var d = b.$1.compareTo(a.$1);
    if (d != 0) return d;
    d = a.$2.compareTo(b.$2);
    return d != 0 ? d : a.$3.compareTo(b.$3);
  });
  final taken = <String>{};
  final assigned = List<String?>.filled(clusters.length, null);
  for (final p in pairs) {
    if (assigned[p.$2] != null || taken.contains(p.$3)) continue;
    assigned[p.$2] = p.$3;
    taken.add(p.$3);
  }
  // shape matches for the rest
  for (var i = 0; i < clusters.length; i++) {
    if (assigned[i] != null) continue;
    for (final e in prev.entries.toList()
      ..sort((a, b) => a.key.compareTo(b.key))) {
      if (taken.contains(e.key) || e.value.$1 != shapes[i]) continue;
      assigned[i] = e.key;
      taken.add(e.key);
      break;
    }
  }
  for (var i = 0; i < clusters.length; i++) {
    if (assigned[i] != null) continue;
    var id = 'c_${_b32Of(shapes[i], 8)}';
    var salt = 0;
    while (taken.contains(id) || prev.containsKey(id)) {
      final sorted = keys[i].toList()..sort();
      id = 'c_${_b32Of('${shapes[i]}|${sorted.join('\n')}|${salt++}', 8)}';
    }
    assigned[i] = id;
    taken.add(id);
  }
  final reg = <String, (String, Set<String>)>{};
  for (var i = 0; i < clusters.length; i++) {
    clusters[i].stableId = assigned[i]!;
    reg[assigned[i]!] = (shapes[i], keys[i]);
  }
  return ClusterRegistry(reg);
}
