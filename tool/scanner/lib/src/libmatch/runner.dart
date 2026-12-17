/// Project-level driver: discovery, per-file content-hash cache, progress and
/// cancellation around [LibMatcher].
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha1;
import 'package:path/path.dart' as p;

import '../config.dart';
import '../nesting_guard.dart';
import '../discovery.dart';
import '../progress.dart';
// Sorted: '../round_to' sorts between '../progress' and '../state_dir'.
import '../round_to.dart'; // roundTo: tryParse-based rounding (replaces double.parse)
import '../state_dir.dart';
import 'lib_matcher.dart';
import 'options.dart';
import 'util_index.dart';
import 'util_index_builder.dart' show libIndexVersion;
import '../json_access.dart';

/// What a run produced.
class LibMatchRun {
  LibMatchRun({
    required this.findings,
    required this.rejects,
    required this.files,
    required this.cachedFiles,
    required this.flutterSuppressed,
    required this.cancelled,
    required this.pureDart,
    this.hiddenNear = const <Map<String, dynamic>>[],
    this.selfSkipped = 0,
  });

  /// Near copies below the default similarity gate (`LibMatchOptions.nearMinSimilarity`): not in
  /// [findings]; shown by `--include-unproven` / `--preset loose` (the footer says how many).
  final List<Map<String, dynamic>> hiddenNear;

  /// Candidates dropped because the code defines the util itself (own helper / own package).
  final int selfSkipped;

  /// Contract Finding JSON maps (kind `replaceable`, plus `libmatch` evidence).
  final List<Map<String, dynamic>> findings;
  final List<LibReject> rejects;
  final int files;
  final int cachedFiles;
  final int flutterSuppressed;
  final bool cancelled;
  final bool pureDart;
}

/// True when the project's pubspec depends on the Flutter SDK.
bool isFlutterProject(String root) {
  try {
    final f = File(p.join(root, 'pubspec.yaml'));
    if (!f.existsSync()) return false;
    final t = f.readAsStringSync();
    return RegExp(
          r'^\s+flutter:\s*\n\s+sdk:\s*flutter',
          multiLine: true,
        ).hasMatch(t) ||
        RegExp(
          r'^\s*flutter:\s*\{\s*sdk:\s*flutter',
          multiLine: true,
        ).hasMatch(t);
  } on Object {
    return false;
  }
}

/// True when [root] is the util package itself (its own `lib/` is the corpus).
bool isUtilPackage(String root) {
  try {
    final f = File(p.join(root, 'pubspec.yaml'));
    return f.existsSync() &&
        RegExp(
          r'^name:\s*saropa_dart_utils\s*$',
          multiLine: true,
        ).hasMatch(f.readAsStringSync());
  } on Object {
    return false;
  }
}

/// The `name:` of [root]'s pubspec, or null.
String? packageNameOf(String root) {
  try {
    final f = File(p.join(root, 'pubspec.yaml'));
    if (!f.existsSync()) return null;
    return RegExp(
      r'^name:\s*([A-Za-z0-9_]+)\s*$',
      multiLine: true,
    ).firstMatch(f.readAsStringSync())?.group(1);
  } on Object {
    return null;
  }
}

class LibMatchRunner {
  LibMatchRunner({
    required this.root,
    required this.index,
    this.options = const LibMatchOptions(),
    this.config = const ScanConfig(),
    ProgressReporter? progress,
    this.cancel,
    this.useCache = true,
    this.useGitignore = true,
    this.maxFileBytes = 1 << 20,
  }) : progress = progress ?? ProgressReporter.none();

  final String root;
  final UtilIndex index;
  final LibMatchOptions options;
  final ScanConfig config;
  final ProgressReporter progress;
  final CancelToken? cancel;
  final bool useCache;
  final bool useGitignore;
  final int maxFileBytes;

  /// Relative paths of the files a run would look at.
  List<String> discover(List<String> paths) {
    final rootN = p.normalize(p.absolute(root));
    final excludes = GlobSet(<String>[
      ...config.exclude,
      if (isUtilPackage(rootN)) 'lib/**',
    ]);
    final low = GlobSet(config.lowPriority);
    final skipLow = config.lowPriorityMode == 'skip';
    final starts = <String>[];
    if (paths.isNotEmpty) {
      starts.addAll(paths);
    } else if (config.include.isNotEmpty) {
      for (final inc in config.include) {
        if (Directory(p.join(rootN, inc)).existsSync() ||
            File(p.join(rootN, inc)).existsSync()) starts.add(inc);
      }
    } else {
      starts.add(rootN);
    }
    return walkDartFiles(
      root: rootN,
      starts: starts,
      excludes: excludes,
      useGitignore: useGitignore,
      // Honour the opt-in worktree exclusion from config.
      excludeWorktrees: config.excludeWorktrees,
      skipFile: (rel) => skipLow && low.matches(rel),
    );
  }

  /// Scans [paths] (absolute; empty = whole project).
  Future<LibMatchRun> run({List<String> paths = const <String>[]}) async {
    final rootN = p.normalize(p.absolute(root));
    final pure = !isFlutterProject(rootN);
    final effective = pure ? options : options.copyWith(allowFlutter: true);
    final cacheKey =
        '$libIndexVersion|${index.data.libHash}|${effective.cacheKey}|pkg:${packageNameOf(rootN)}';
    final matcher = LibMatcher(
      index,
      options: effective,
      projectPackage: packageNameOf(rootN),
    );
    progress.start(<String>['discover', 'libmatch']);
    final files = discover(paths);
    progress.beginPhase('libmatch', total: files.length);

    const cacheRel = 'libmatch/cache.json';
    final secret = useCache ? userSecret() : null;
    final cache = <String, dynamic>{};
    if (secret != null) {
      // Entries are trusted only with a valid body hash + per-user HMAC seal (a committed cache is ignored).
      try {
        final text = readStateText(rootN, cacheRel);
        if (text != null) {
          final d = jsonDecode(text) as Map<String, dynamic>;
          if (d['key'] == cacheKey) {
            ((d['files'] as Map<String, dynamic>?) ?? const <String, dynamic>{})
                .forEach((rel, v) {
              if (v is! Map<String, dynamic> ||
                  v['h'] is! String ||
                  v['f'] is! List ||
                  v['b'] is! String) return;
              if (sha256Hex(jsonEncode(v['f'])) != v['b']) return;
              if (!verifySeal(
                  v['s'] as String?,
                  <String>[
                    cacheKey,
                    rel,
                    // WHY: typed reader (json_access) instead of a raw literal-key cast; wrong/missing key -> FormatException, not TypeError.
                    jsonReq<String>(v, 'h'),
                    jsonReq<String>(v, 'b'),
                  ],
                  secret: secret)) return;
              cache[rel] = v;
            });
          }
        }
      } on Object {
        cache.clear();
      }
    }
    final fresh = <String, dynamic>{};
    final findings = <Map<String, dynamic>>[];
    final rejects = <LibReject>[];
    var done = 0;
    var cached = 0;
    var cancelled = false;
    for (final rel in files) {
      if (cancel?.isCancelled ?? false) {
        cancelled = true;
        break;
      }
      final abs = p.join(rootN, rel);
      String? src;
      try {
        final st = File(abs).statSync();
        if (st.size <= maxFileBytes) {
          src = File(abs).readAsStringSync();
          // Skip hostile, extremely deep sources (stack overflow in the recursive passes).
          if (nestingProblem(src) != null) src = null;
        }
      } on Object {
        src = null;
      }
      if (src != null) {
        final h = sha1.convert(utf8.encode(src)).toString();
        final hit = cache[rel];
        if (hit is Map<String, dynamic> && hit['h'] == h) {
          findings.addAll(
            (jsonReq<List<dynamic>>(hit, 'f')).cast<Map<String, dynamic>>(),
          );
          fresh[rel] = hit;
          cached++;
        } else {
          final r = matcher.matchSource(rel, src);
          final js = <Map<String, dynamic>>[
            for (final f in r.findings) f.toJson(),
          ];
          findings.addAll(js);
          rejects.addAll(r.rejects);
          final b = sha256Hex(jsonEncode(js));
          fresh[rel] = <String, dynamic>{
            'h': h,
            'f': js,
            'b': b,
            's': sealBody(<String>[cacheKey, rel, h, b], secret: secret),
          };
        }
      }
      done++;
      progress.advance(
        'libmatch',
        done,
        files.length,
        file: rel,
        cached: cached,
      );
      if (done % 16 == 0) await Future<void>.delayed(Duration.zero);
    }
    if (secret != null && !cancelled) {
      writeStateText(
        rootN,
        cacheRel,
        jsonEncode(<String, dynamic>{'key': cacheKey, 'files': fresh}),
      );
    }
    if (config.lowPriorityMode == 'low') {
      // Same treatment as the main scan: tests/examples are reported at reduced
      // confidence and never auto-fixed as `safe`.
      for (var i = 0; i < findings.length; i++) {
        final f = findings[i];
        if (!matchesAny(jsonReq<String>(f, 'file'), config.lowPriority))
          continue;
        final fix = f['fix'] as Map<String, dynamic>?;
        findings[i] = <String, dynamic>{
          ...f,
          'severity': 'info',
          'message': '${f['message']} (low priority: test/example code)',
          'confidence': roundTo(
            (((f['confidence'] as num?) ?? 0) * config.lowPriorityFactor)
                .toDouble(),
            3,
          ),
          if (fix != null)
            'fix': <String, dynamic>{
              ...fix,
              'safety': fix['safety'] == 'safe' ? 'review' : fix['safety'],
            },
        };
      }
    }
    // Default view: near copies under the similarity gate are held back (see LibMatchOptions.nearMinSimilarity).
    final hiddenNear = <Map<String, dynamic>>[];
    final shown = <Map<String, dynamic>>[];
    for (final f in findings) {
      final ev = f['libmatch'];
      final isNear = ev is Map && ev['tier'] == 'near';
      final sim = isNear ? ((ev['similarity'] as num?) ?? 0).toDouble() : 1.0;
      (isNear && !effective.showsNear(sim) ? hiddenNear : shown).add(f);
    }
    progress.done(<String, dynamic>{
      'files': done,
      'findings': shown.length,
      'hiddenNear': hiddenNear.length,
      'cached': cached,
    });
    return LibMatchRun(
      findings: shown,
      hiddenNear: hiddenNear,
      selfSkipped: matcher.stats.selfSkipped,
      rejects: rejects,
      files: done,
      cachedFiles: cached,
      flutterSuppressed: matcher.stats.flutterSuppressed,
      cancelled: cancelled,
      pureDart: pure,
    );
  }
}
