/// Applies Findings' `fix.edits` safely. See plans/scanner/ARCHITECTURE.md.
library;

import 'dart:io';

import 'package:path/path.dart' as p;

import '../catalog/catalog.dart' show isAllowedFixImportUri;
import 'diff.dart';
import 'fix_types.dart';
import 'imports.dart';
import 'journal.dart';
import 'text_utils.dart';

export 'fix_types.dart' show FixResult, SkippedFix, kSafetyTiers;

class _Edit {
  _Edit(this.path, this.start, this.end, this.text);
  final String path;
  final int start;
  final int end;
  final String text;
}

class _Loaded {
  _Loaded(this.bytes, this.src) : errors = syntaxErrorCount(src.text);
  final List<int> bytes;
  final SourceFile src;
  final int errors;
}

/// Applies fixes from Findings (plain JSON maps) to files under a root.
class FixRunner {
  final Map<String, _Loaded?> _cache = <String, _Loaded?>{};
  final List<String> _warnings = <String>[];

  _Loaded? _load(String abs) => _cache.putIfAbsent(abs, () {
    final File f = File(abs);
    if (!f.existsSync()) return null;
    final List<int> bytes = f.readAsBytesSync();
    final SourceFile? s = SourceFile.decode(bytes);
    return s == null ? null : _Loaded(bytes, s);
  });

  /// Applies (or, with [dryRun], previews) the fixes in [findings].
  ///
  /// Only fixes whose safety is at or below [maxSafety] and whose ruleId is in
  /// [rules] (when given) are considered. Idempotent: edits whose target text
  /// already equals the replacement are skipped. [limit] caps the number of
  /// findings applied (input order); the rest are reported as skipped.
  ///
  /// A fix whose edits make a file fail to parse is rolled back on its own:
  /// the other fixes in that file are kept (found by adding them one by one).
  Future<FixResult> run({
    required String root,
    required List<Map<String, dynamic>> findings,
    String maxSafety = 'safe',
    bool dryRun = false,
    Set<String>? rules,
    int? limit,
  }) async {
    _cache.clear();
    _warnings.clear();
    final String rootAbs = p.normalize(p.absolute(root));
    final List<SkippedFix> skipped = <SkippedFix>[];
    final int maxRank = safetyRank(maxSafety);

    String rel(String abs) =>
        p.relative(abs, from: rootAbs).replaceAll(r'\', '/');
    SkippedFix skip(FixFinding f, String why) =>
        SkippedFix(f.ruleId, f.file, f.range.toString(), why);

    // ---- 1. filter + resolve edits against current file text -------------
    final Map<int, List<_Edit>> resolved = <int, List<_Edit>>{};
    final Map<int, FixFinding> accepted = <int, FixFinding>{};
    // Accepted edits per file for overlap detection.
    final Map<String, List<_Edit>> taken = <String, List<_Edit>>{};

    for (int i = 0; i < findings.length; i++) {
      final FixFinding? f;
      try {
        f = FixFinding.tryParse(i, findings[i]);
      } on Object catch (e) {
        skipped.add(SkippedFix('', '', '', 'malformed finding: $e'));
        continue;
      }
      if (f == null) continue;
      if (rules != null && !rules.contains(f.ruleId)) continue;
      if (safetyRank(f.safety) > maxRank) {
        skipped.add(skip(f, 'safety ${f.safety} exceeds $maxSafety'));
        continue;
      }
      if (f.edits.isEmpty) {
        skipped.add(skip(f, 'no edits'));
        continue;
      }
      final List<_Edit> es = <_Edit>[];
      String? problem;
      int noops = 0;
      for (final FixEdit e in f.edits) {
        final String abs = p.normalize(
          p.isAbsolute(e.file) ? e.file : p.join(rootAbs, e.file),
        );
        if (!p.isWithin(rootAbs, abs)) {
          problem = 'path outside root: ${e.file}';
          break;
        }
        try {
          // Real-path containment: refuses symlinked files/dirs (F1/F2).
          safeProjectPath(rootAbs, abs);
        } on UnsafePathException catch (ex) {
          problem = 'unsafe path (${ex.message}): ${e.file}';
          break;
        }
        final _Loaded? l = _load(abs);
        if (l == null) {
          problem = 'cannot read file as UTF-8: ${e.file}';
          break;
        }
        final String text = l.src.text;
        final List<int> starts = lineStarts(text);
        final int? s = toOffset(
          text,
          starts,
          e.range.startLine,
          e.range.startCol,
        );
        final int? en = toOffset(text, starts, e.range.endLine, e.range.endCol);
        if (s == null || en == null || en < s) {
          problem = 'range out of bounds: ${e.range}';
          break;
        }
        final String cur = text.substring(s, en);
        final String nt = normalizeEol(e.newText, l.src.eol);
        if (e.oldText != null && normalizeEol(e.oldText!, l.src.eol) != cur) {
          problem = 'stale: text at ${e.range} changed';
          break;
        }
        if (cur == nt) {
          noops++;
          continue;
        }
        if (e.oldText == null &&
            f.snippet.isNotEmpty &&
            _sameRange(e.range, f.range) &&
            !_snippetMatches(cur, f.snippet)) {
          problem = 'stale: text at ${e.range} no longer matches the finding';
          break;
        }
        es.add(_Edit(abs, s, en, nt));
      }
      if (problem != null) {
        skipped.add(skip(f, problem));
        continue;
      }
      if (es.isEmpty) {
        skipped.add(skip(f, noops > 0 ? 'already applied' : 'no edits'));
        continue;
      }
      if (limit != null && accepted.length >= limit) {
        skipped.add(skip(f, 'over --limit $limit'));
        continue;
      }
      // Overlap within the finding.
      if (_overlapAny(es, es, selfCompare: true)) {
        skipped.add(skip(f, 'overlapping edits within finding'));
        continue;
      }
      // Overlap with already accepted edits.
      bool clash = false;
      for (final _Edit e in es) {
        if (_overlapAny(<_Edit>[e], taken[e.path] ?? <_Edit>[])) {
          clash = true;
          break;
        }
      }
      if (clash) {
        skipped.add(skip(f, 'overlaps another fix'));
        continue;
      }
      for (final _Edit e in es) {
        (taken[e.path] ??= <_Edit>[]).add(e);
      }
      resolved[i] = es;
      accepted[i] = f;
    }

    // ---- 2. library resolution for import insertion ----------------------
    final Map<String, String?> libOf = <String, String?>{};
    String? libraryFor(String abs) => libOf.putIfAbsent(abs, () {
      final _Loaded? l = _load(abs);
      if (l == null) return null;
      final ({String? name, String? uri})? po = partOf(l.src.text);
      if (po == null) return abs;
      if (po.uri != null) {
        final String t = p.normalize(p.join(p.dirname(abs), po.uri!));
        return File(t).existsSync() ? t : null;
      }
      return _findLibraryByName(rootAbs, abs, po.name!);
    });

    for (final int i in accepted.keys.toList()) {
      final FixFinding f = accepted[i]!;
      if (f.addImports.isEmpty) continue;
      for (final String path in resolved[i]!.map((_Edit e) => e.path).toSet()) {
        if (libraryFor(path) == null) {
          skipped.add(
            skip(f, 'cannot locate library for part file ${rel(path)}'),
          );
          _drop(i, accepted, resolved, taken);
          break;
        }
      }
    }

    // ---- 3. build, validate, drop failures, repeat ------------------------
    // Text of [path] with the fixes in [idxs] applied (edits + wanted imports).
    // Import problems are recorded in [fail] per finding index.
    String textOf(String path, Iterable<int> idxs, Map<int, String> fail) {
      final List<_Edit> es = <_Edit>[
        for (final int i in idxs)
          for (final _Edit e in resolved[i]!)
            if (e.path == path) e,
      ];
      String t = es.isEmpty
          ? _load(path)!.src.text
          : _applyEdits(_load(path)!.src.text, es);
      final Map<String, ({Set<String> symbols, Set<int> by})> m =
          <String, ({Set<String> symbols, Set<int> by})>{};
      for (final int i in idxs) {
        final FixFinding f = accepted[i]!;
        if (f.addImports.isEmpty) continue;
        for (final String ep in resolved[i]!.map((_Edit e) => e.path).toSet()) {
          if (libraryFor(ep) != path) continue;
          for (final String uri in f.addImports) {
            if (!isAllowedFixImportUri(uri)) {
              fail[i] =
                  'import not allowed (only package:saropa_dart_utils/ URIs)';
              continue;
            }
            final ({Set<String> symbols, Set<int> by}) cur =
                m[uri] ?? (symbols: <String>{}, by: <int>{});
            cur.symbols.addAll(f.importSymbols[uri] ?? const <String>[]);
            cur.by.add(i);
            m[uri] = cur;
          }
        }
      }
      for (final String uri in m.keys.toList()..sort(_importOrder)) {
        final ({Set<String> symbols, Set<int> by}) v = m[uri]!;
        final ImportOutcome o = ensureImport(
          t,
          uri,
          _load(path)!.src.eol,
          symbols: v.symbols.toList()..sort(),
        );
        if (o.blocked != null) {
          for (final int i in v.by) {
            fail[i] = 'import $uri: ${o.blocked}';
          }
        } else {
          t = o.text!;
        }
      }
      return t;
    }

    Set<String> involvedFiles() {
      final Set<String> out = <String>{};
      for (final int i in accepted.keys) {
        for (final _Edit e in resolved[i]!) {
          out.add(e.path);
          if (accepted[i]!.addImports.isNotEmpty) out.add(libraryFor(e.path)!);
        }
      }
      return out;
    }

    Map<String, String> outputs = <String, String>{};
    while (true) {
      final Map<int, String> failures = <int, String>{};
      final Map<String, String> texts = <String, String>{};
      for (final String path in involvedFiles()) {
        if (_load(path) == null) {
          for (final int i in accepted.keys) {
            if (accepted[i]!.addImports.isNotEmpty &&
                resolved[i]!.any((_Edit e) => libraryFor(e.path) == path)) {
              failures[i] = 'library file not readable: ${rel(path)}';
            }
          }
          continue;
        }
        texts[path] = textOf(path, accepted.keys, failures);
      }
      if (failures.isEmpty) {
        // parse validation of every changed file; roll back one fix at a time
        for (final String bad in texts.keys.toList()) {
          final _Loaded l = _load(bad)!;
          if (texts[bad] == l.src.text ||
              syntaxErrorCount(texts[bad]!) <= l.errors)
            continue;
          final List<int> cands =
              accepted.keys
                  .where(
                    (int i) => resolved[i]!.any(
                      (_Edit e) =>
                          e.path == bad ||
                          (accepted[i]!.addImports.isNotEmpty &&
                              libraryFor(e.path) == bad),
                    ),
                  )
                  .toList()
                ..sort();
          final Set<int> kept = <int>{};
          for (final int c in cands) {
            final Set<int> trial = <int>{
              ...accepted.keys.where((int i) => !cands.contains(i)),
              ...kept,
              c,
            };
            final String t = textOf(bad, trial, <int, String>{});
            if (t == l.src.text || syntaxErrorCount(t) <= l.errors) {
              kept.add(c);
            } else {
              failures[c] =
                  'result failed to parse; rolled back this fix only (${rel(bad)})';
            }
          }
          if (failures.isEmpty) {
            // Every fix parses alone but not together: drop the last candidate.
            failures[cands.last] =
                'result failed to parse; rolled back this fix only (${rel(bad)})';
          }
          break; // revalidate from scratch after the drops
        }
      }
      if (failures.isEmpty) {
        outputs = texts;
        break;
      }
      failures.forEach((int i, String why) {
        if (accepted.containsKey(i)) {
          skipped.add(skip(accepted[i]!, why));
          _drop(i, accepted, resolved, taken);
        }
      });
    }

    // ---- 4. diff, journal, write -----------------------------------------
    final List<String> changedAbs =
        outputs.keys
            .where((String k) => outputs[k] != _load(k)!.src.text)
            .toList()
          ..sort();
    final StringBuffer diff = StringBuffer();
    for (final String path in changedAbs) {
      diff.write(unifiedDiff(rel(path), _load(path)!.src.text, outputs[path]!));
    }
    final List<String> changedRel = changedAbs.map(rel).toList();

    String? runId;
    if (!dryRun && changedAbs.isNotEmpty) {
      final Map<String, List<int>> originals = <String, List<int>>{};
      final Map<String, List<int>> afters = <String, List<int>>{};
      for (final String path in changedAbs) {
        originals[rel(path)] = _load(path)!.bytes;
        afters[rel(path)] = _load(path)!.src.encode(outputs[path]!);
      }
      runId = writeJournal(rootAbs, originals, afters);
      final List<String> written = <String>[];
      try {
        for (final String path in changedAbs) {
          atomicWrite(path, afters[rel(path)]!, root: rootAbs);
          written.add(path);
        }
      } on Object {
        for (final String w in written) {
          atomicWrite(w, originals[rel(w)]!, root: rootAbs);
        }
        rethrow;
      }
    }

    return FixResult(
      runId: runId,
      dryRun: dryRun,
      appliedCount: accepted.length,
      applied: <Map<String, dynamic>>[
        for (final int i in accepted.keys.toList()..sort()) findings[i],
      ],
      skipped: skipped,
      changedFiles: changedRel,
      diff: diff.toString(),
      warnings: List<String>.of(_warnings),
    );
  }

  /// Restores the files of an earlier run (latest not-yet-undone by default).
  /// Refuses (StateError) if any file was modified since, unless [force].
  Future<void> undo(String root, {String? runId, bool force = false}) async {
    restoreJournal(p.normalize(p.absolute(root)), runId: runId, force: force);
  }
}

int _importOrder(String a, String b) => a.compareTo(b);

bool _sameRange(FixRange a, FixRange b) =>
    a.startLine == b.startLine &&
    a.startCol == b.startCol &&
    a.endLine == b.endLine &&
    a.endCol == b.endCol;

bool _snippetMatches(String cur, String snippet) {
  String n(String s) => s.replaceAll(RegExp(r'\s+'), ' ').trim();
  final String a = n(cur), b = n(snippet);
  if (b.isEmpty) return true;
  return a.contains(b) || b.contains(a);
}

void _drop(
  int i,
  Map<int, FixFinding> accepted,
  Map<int, List<_Edit>> resolved,
  Map<String, List<_Edit>> taken,
) {
  accepted.remove(i);
  final List<_Edit>? es = resolved.remove(i);
  if (es == null) return;
  for (final _Edit e in es) {
    taken[e.path]?.remove(e);
  }
}

/// True when any edit in [a] overlaps any in [b]. Identical edits (same span
/// and text) are treated as duplicates, not overlaps. Zero-width edits at the
/// same position conflict unless identical.
bool _overlapAny(List<_Edit> a, List<_Edit> b, {bool selfCompare = false}) {
  for (int i = 0; i < a.length; i++) {
    for (int j = selfCompare ? i + 1 : 0; j < b.length; j++) {
      final _Edit x = a[i], y = b[j];
      if (x.path != y.path) continue;
      if (x.start == y.start && x.end == y.end && x.text == y.text) {
        continue;
      }
      final bool zero = x.start == x.end || y.start == y.end;
      if (zero) {
        if (x.start == y.start && x.end == y.end) return true;
        // insertion strictly inside the other span
        if (x.start < y.end && y.start < x.end) return true;
        if (x.start == x.end && x.start > y.start && x.start < y.end)
          return true;
        if (y.start == y.end && y.start > x.start && y.start < x.end)
          return true;
        continue;
      }
      if (x.start < y.end && y.start < x.end) return true;
    }
  }
  return false;
}

String _applyEdits(String text, List<_Edit> edits) {
  // Dedupe identical edits, then apply bottom-up.
  final List<_Edit> list = <_Edit>[];
  for (final _Edit e in edits) {
    if (!list.any(
      (_Edit o) => o.start == e.start && o.end == e.end && o.text == e.text,
    )) {
      list.add(e);
    }
  }
  list.sort((_Edit a, _Edit b) {
    final int c = b.start.compareTo(a.start);
    return c != 0 ? c : b.end.compareTo(a.end);
  });
  String t = text;
  for (final _Edit e in list) {
    t = t.replaceRange(e.start, e.end, e.text);
  }
  return t;
}

String? _findLibraryByName(String rootAbs, String partPath, String name) {
  bool matches(File f) {
    if (f.path == partPath || !f.path.endsWith('.dart')) return false;
    final _Loaded? l = FixRunner()._load(f.path);
    return l != null && libraryName(l.src.text) == name;
  }

  final Directory dir = Directory(p.dirname(partPath));
  for (final FileSystemEntity e in dir.listSync()) {
    if (e is File && matches(e)) return p.normalize(e.path);
  }
  for (final FileSystemEntity e in Directory(
    rootAbs,
  ).listSync(recursive: true, followLinks: false)) {
    if (e is File && !e.path.contains('${p.separator}.') && matches(e)) {
      return p.normalize(e.path);
    }
  }
  return null;
}
