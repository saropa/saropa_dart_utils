/// Applies Findings' `fix.edits` safely. See plans/scanner/ARCHITECTURE.md.
library;

import 'dart:io';

import 'package:path/path.dart' as p;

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
  /// already equals the replacement are skipped.
  Future<FixResult> run({
    required String root,
    required List<Map<String, dynamic>> findings,
    String maxSafety = 'safe',
    bool dryRun = false,
    Set<String>? rules,
  }) async {
    _cache.clear();
    _warnings.clear();
    final String rootAbs = p.normalize(p.absolute(root));
    final List<SkippedFix> skipped = <SkippedFix>[];
    final int maxRank = safetyRank(maxSafety);

    String rel(String abs) => p.relative(abs, from: rootAbs).replaceAll(r'\', '/');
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
            p.isAbsolute(e.file) ? e.file : p.join(rootAbs, e.file));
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
        final int? s =
            toOffset(text, starts, e.range.startLine, e.range.startCol);
        final int? en = toOffset(text, starts, e.range.endLine, e.range.endCol);
        if (s == null || en == null || en < s) {
          problem = 'range out of bounds: ${e.range}';
          break;
        }
        final String cur = text.substring(s, en);
        final String nt = normalizeEol(e.newText, l.src.eol);
        if (e.oldText != null &&
            normalizeEol(e.oldText!, l.src.eol) != cur) {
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
          skipped.add(skip(f, 'cannot locate library for part file ${rel(path)}'));
          _drop(i, accepted, resolved, taken);
          break;
        }
      }
    }

    // ---- 3. build, validate, drop failures, repeat ------------------------
    Map<String, String> outputs = <String, String>{};
    while (true) {
      final Map<String, String> texts = <String, String>{};
      final Map<String, List<_Edit>> byFile = <String, List<_Edit>>{};
      for (final int i in accepted.keys) {
        for (final _Edit e in resolved[i]!) {
          (byFile[e.path] ??= <_Edit>[]).add(e);
        }
      }
      byFile.forEach((String path, List<_Edit> es) {
        texts[path] = _applyEdits(_load(path)!.src.text, es);
      });

      // imports, per library file
      final Map<String, Map<String, ({Set<String> symbols, Set<int> by})>> want =
          <String, Map<String, ({Set<String> symbols, Set<int> by})>>{};
      for (final int i in accepted.keys) {
        final FixFinding f = accepted[i]!;
        for (final String path in resolved[i]!.map((_Edit e) => e.path).toSet()) {
          final String lib = libraryFor(path)!;
          for (final String uri in f.addImports) {
            final Map<String, ({Set<String> symbols, Set<int> by})> m =
                want.putIfAbsent(lib, () => {});
            final ({Set<String> symbols, Set<int> by}) cur =
                m[uri] ?? (symbols: <String>{}, by: <int>{});
            cur.symbols.addAll(f.importSymbols[uri] ?? const <String>[]);
            cur.by.add(i);
            m[uri] = cur;
          }
        }
      }
      final Map<int, String> failures = <int, String>{};
      want.forEach((String lib, Map<String, ({Set<String> symbols, Set<int> by})> m) {
        final _Loaded? l = _load(lib);
        if (l == null) {
          for (final ({Set<String> symbols, Set<int> by}) v in m.values) {
            for (final int i in v.by) {
              failures[i] = 'library file not readable: ${rel(lib)}';
            }
          }
          return;
        }
        String t = texts[lib] ?? l.src.text;
        for (final String uri in m.keys.toList()..sort(_importOrder)) {
          final ({Set<String> symbols, Set<int> by}) v = m[uri]!;
          final ImportOutcome o = ensureImport(t, uri, l.src.eol,
              symbols: v.symbols.toList()..sort());
          if (o.blocked != null) {
            for (final int i in v.by) {
              failures[i] = 'import $uri: ${o.blocked}';
            }
          } else {
            t = o.text!;
          }
        }
        texts[lib] = t;
      });

      // parse validation of every changed file
      final Set<String> badFiles = <String>{};
      texts.forEach((String path, String t) {
        final _Loaded l = _load(path)!;
        if (t != l.src.text && syntaxErrorCount(t) > l.errors) {
          badFiles.add(path);
        }
      });
      for (final String bad in badFiles) {
        for (final int i in accepted.keys) {
          final bool touches = resolved[i]!.any(
              (_Edit e) => e.path == bad || (accepted[i]!.addImports.isNotEmpty && libraryFor(e.path) == bad));
          if (touches) {
            failures[i] = 'result failed to parse; rolled back ${rel(bad)}';
          }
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
    final List<String> changedAbs = outputs.keys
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

void _drop(int i, Map<int, FixFinding> accepted, Map<int, List<_Edit>> resolved,
    Map<String, List<_Edit>> taken) {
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
        if (x.start == x.end && x.start > y.start && x.start < y.end) return true;
        if (y.start == y.end && y.start > x.start && y.start < x.end) return true;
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
    if (!list.any((_Edit o) => o.start == e.start && o.end == e.end && o.text == e.text)) {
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
  for (final FileSystemEntity e in Directory(rootAbs).listSync(recursive: true, followLinks: false)) {
    if (e is File && !e.path.contains('${p.separator}.') && matches(e)) {
      return p.normalize(e.path);
    }
  }
  return null;
}
