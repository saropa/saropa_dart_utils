/// Hints for repeated-code findings: when a `saropa_dart_utils` member is
/// similar to a cluster, say so ("saropa_dart_utils already has X") instead of
/// proposing a brand-new local helper.
library;

import 'dart:io';

import 'package:path/path.dart' as p;

import '../libmatch/lib_matcher.dart';
import '../libmatch/options.dart';
import '../libmatch/util_index.dart';

bool _overlaps(Map<String, dynamic> a, Map<String, dynamic> b) {
  final ra = a['range'] as Map<String, dynamic>,
      rb = b['range'] as Map<String, dynamic>;
  return (ra['startLine'] as int) <= (rb['endLine'] as int) &&
      (rb['startLine'] as int) <= (ra['endLine'] as int);
}

/// Adds `cluster.libraryHint` and a message suffix to the repeated-code
/// finding maps in [findings] whose block overlaps a library match. Reads each
/// affected file once (at most [maxFiles]). Never throws.
void applyLibraryHints(
  List<Map<String, dynamic>> findings,
  UtilIndex index,
  String root, {
  int maxFiles = 150,
}) {
  try {
    final byFile = <String, List<Map<String, dynamic>>>{};
    for (final f in findings) {
      (byFile[f['file'] as String] ??= <Map<String, dynamic>>[]).add(f);
    }
    final matcher = LibMatcher(
      index,
      options: LibMatchOptions.preset(LibMatchPreset.loose)
          .copyWith(allowFlutter: true),
    );
    var n = 0;
    final hintByCluster = <Object, Map<String, dynamic>>{};
    for (final e in byFile.entries) {
      if (n++ >= maxFiles) break;
      final file = File(p.join(root, e.key));
      if (!file.existsSync() || file.lengthSync() > (1 << 20)) continue;
      final r = matcher.matchSource(e.key, file.readAsStringSync());
      for (final lf in r.findings) {
        final lj = lf.toJson();
        for (final f in e.value) {
          if (!_overlaps(lj, f)) continue;
          final ev = lj['libmatch'] as Map<String, dynamic>;
          final cl = f['cluster'] as Map<String, dynamic>;
          hintByCluster.putIfAbsent(
            cl['id'] as Object,
            () => <String, dynamic>{
              'util': ev['util'],
              'ruleId': lj['ruleId'],
              'tier': ev['tier'],
              'similarity': ev['similarity'],
            },
          );
        }
      }
    }
    for (final f in findings) {
      final cl = f['cluster'] as Map<String, dynamic>;
      final h = hintByCluster[cl['id']];
      if (h == null) continue;
      cl['libraryHint'] = h;
      f['message'] =
          '${f['message']}; saropa_dart_utils already has `${h['util']}`';
    }
  } on Object {
    // hints are best effort
  }
}
