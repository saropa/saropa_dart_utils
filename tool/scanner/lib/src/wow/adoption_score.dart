// Feature 1: Utils-adoption score per file / package with trend history.
//
// adoption% = adopted / (adopted + replaceable) * 100, where `adopted` is the
// number of call sites already using saropa_dart_utils members and
// `replaceable` is the number of `replaceable` findings still left.
// CLI: saropa_scan score [--history] ; history lives in .saropa/scan/history.
import 'dart:convert';
import 'dart:io';

import '../json_access.dart'; // jsonReq/jsonOpt: lint-clean map reads
// Sorted: '../round_to' sorts between '../json_access' and '../state_dir'.
import '../round_to.dart'; // roundTo: tryParse-based rounding (replaces double.parse)
import '../state_dir.dart';
import 'common.dart';

/// Counts usages of any of [memberNames] in [source] (`.name` or `name(`),
/// ignoring comment-only lines. Only counted when the file imports the lib.
int countUtilUsages(String source, Set<String> memberNames) {
  if (!source.contains('package:saropa_dart_utils/')) return 0;
  if (memberNames.isEmpty) return 0;
  final String alt = memberNames.map(RegExp.escape).join('|');
  final RegExp re = RegExp(r'(?:\.|\b)(?:' + alt + r')\b');
  int n = 0;
  for (final String line in source.split('\n')) {
    final String t = line.trimLeft();
    if (t.startsWith('//') || t.startsWith('import ')) continue;
    n += re.allMatches(line).length;
  }
  return n;
}

/// Package bucket for [file]: first two path segments (`lib/src`), or the
/// first segment for top-level files.
String packageOf(String file) {
  final List<String> parts = file.replaceAll(r'\', '/').split('/');
  if (parts.length <= 1) return '.';
  return parts.length == 2 ? parts.first : '${parts[0]}/${parts[1]}';
}

/// Score for one bucket. [percent] is null when nothing was measurable.
class AdoptionScore {
  AdoptionScore(this.adopted, this.replaceable);
  final int adopted;
  final int replaceable;
  double? get percent {
    final int total = adopted + replaceable;
    return total == 0 ? null : adopted * 100.0 / total;
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'adopted': adopted,
        'replaceable': replaceable,
        'percent': percent == null ? null : roundTo(percent!, 1),
      };
}

/// Result of [computeAdoption].
class AdoptionReport {
  AdoptionReport(this.overall, this.perFile, this.perPackage);
  final AdoptionScore overall;
  final Map<String, AdoptionScore> perFile;
  final Map<String, AdoptionScore> perPackage;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'overall': overall.toJson(),
        'perPackage': <String, dynamic>{
          for (final MapEntry<String, AdoptionScore> e in perPackage.entries)
            e.key: e.value.toJson(),
        },
        'perFile': <String, dynamic>{
          for (final MapEntry<String, AdoptionScore> e in perFile.entries)
            e.key: e.value.toJson(),
        },
      };
}

/// Computes adoption. [adoptedByFile] maps file -> util call sites already used.
AdoptionReport computeAdoption(
  List<Finding> findings,
  Map<String, int> adoptedByFile,
) {
  final Map<String, int> repl = <String, int>{};
  for (final Finding f in findings) {
    if (!isReplaceable(f)) continue;
    repl.update(findingFile(f), (int v) => v + 1, ifAbsent: () => 1);
  }
  final Set<String> files = <String>{...repl.keys, ...adoptedByFile.keys};
  final Map<String, AdoptionScore> perFile = <String, AdoptionScore>{};
  final Map<String, List<int>> pk = <String, List<int>>{};
  int a = 0, r = 0;
  for (final String f in (files.toList()..sort())) {
    final int ad = adoptedByFile[f] ?? 0;
    final int rp = repl[f] ?? 0;
    perFile[f] = AdoptionScore(ad, rp);
    final List<int> b = pk.putIfAbsent(packageOf(f), () => <int>[0, 0]);
    b[0] += ad;
    b[1] += rp;
    a += ad;
    r += rp;
  }
  final Map<String, AdoptionScore> perPackage = <String, AdoptionScore>{
    for (final MapEntry<String, List<int>> e in pk.entries)
      e.key: AdoptionScore(e.value[0], e.value[1]),
  };
  return AdoptionReport(AdoptionScore(a, r), perFile, perPackage);
}

/// Writes a snapshot to `<projectDir>/.saropa/scan/history/adoption_<ts>.json`.
/// [now] is injectable for tests. Returns the file written.
File appendAdoptionHistory(
  String projectDir,
  AdoptionReport report, {
  DateTime? now,
}) {
  final DateTime t = (now ?? DateTime.now()).toUtc();
  final String stamp = t.toIso8601String().replaceAll(RegExp(r'[:.]'), '-');
  final String rel = 'history/adoption_$stamp.json';
  final bool ok = writeStateText(
    projectDir,
    rel,
    const JsonEncoder.withIndent('  ').convert(<String, dynamic>{
      'timestamp': t.toIso8601String(),
      'overall': report.overall.toJson(),
      'perPackage': report.toJson()['perPackage'],
    }),
  );
  if (!ok)
    throw FileSystemException(
      'refusing to write .saropa/scan state (symlink or outside project)',
      projectDir,
    );
  return File('$projectDir/$stateDirName/$rel');
}

/// One point of the trend.
class TrendPoint {
  TrendPoint(this.timestamp, this.percent, this.delta);
  final String timestamp;
  final double? percent;

  /// Change versus the previous point (null for the first / unmeasurable).
  final double? delta;
}

/// Loads adoption history oldest-first with deltas. Corrupt files are skipped.
List<TrendPoint> loadAdoptionTrend(String projectDir) {
  final Directory dir = Directory('$projectDir/$stateDirName/history');
  if (!dir.existsSync()) return <TrendPoint>[];
  final List<File> files = dir
      .listSync()
      .whereType<File>()
      .where((File f) => f.uri.pathSegments.last.startsWith('adoption_'))
      .toList()
    ..sort((File a, File b) => a.path.compareTo(b.path));
  final List<TrendPoint> out = <TrendPoint>[];
  double? prev;
  for (final File f in files) {
    try {
      final Map<String, dynamic> j =
          jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
      // jsonReq keeps the old fail-fast (missing key -> caught below, file skipped).
      final Map<dynamic, dynamic> overall = jsonReq<Map<dynamic, dynamic>>(
        j,
        'overall',
      );
      final double? p = jsonOpt<num>(overall, 'percent')?.toDouble();
      out.add(
        TrendPoint(
          jsonReq<String>(j, 'timestamp'),
          p,
          (p != null && prev != null) ? p - prev : null,
        ),
      );
      if (p != null) prev = p;
    } on Object {
      continue;
    }
  }
  return out;
}

/// One-line text rendering, e.g. `Adoption 42.5% (+3.1 vs last)`.
String renderAdoptionLine(AdoptionReport r, List<TrendPoint> trend) {
  final double? p = r.overall.percent;
  if (p == null)
    return 'Adoption n/a (no util usages or replaceable code found)';
  final double? d = trend.isEmpty ? null : trend.last.delta;
  final String ds =
      d == null ? '' : ' (${d >= 0 ? '+' : ''}${d.toStringAsFixed(1)} vs last)';
  return 'Adoption ${p.toStringAsFixed(1)}%$ds';
}
