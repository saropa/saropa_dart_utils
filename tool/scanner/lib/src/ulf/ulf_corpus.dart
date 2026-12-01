/// Builds a [UlfCorpus]: files -> hasher -> node table (+ line tables).
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:analyzer/dart/analysis/features.dart';
import 'package:analyzer/dart/analysis/utilities.dart';

import '../nesting_guard.dart';
import 'node_table.dart';
import 'ulf_hasher.dart';
import 'ulf_options.dart';

class UlfFile {
  UlfFile(this.path, this.lib, this.lineStarts, this.nodeFrom, this.nodeTo);
  final String path;
  final bool lib;
  final Int32List lineStarts;
  final int nodeFrom;
  final int nodeTo;
  int lineOf(int offset) {
    var lo = 0, hi = lineStarts.length - 1;
    while (lo < hi) {
      final mid = (lo + hi + 1) >> 1;
      if (lineStarts[mid] <= offset) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return lo + 1;
  }
}

/// Lists `.dart` files under [root] (skips generated + build dirs).
List<String> listDartFiles(String root) {
  final out = <String>[];
  final t = FileSystemEntity.typeSync(root);
  if (t == FileSystemEntityType.file) return <String>[root];
  if (t != FileSystemEntityType.directory) return out;
  for (final e in Directory(
    root,
  ).listSync(recursive: true, followLinks: false)) {
    if (e is! File) continue;
    final p = e.path;
    if (!p.endsWith('.dart') ||
        p.endsWith('.g.dart') ||
        p.endsWith('.freezed.dart'))
      continue;
    if (p.contains('/.dart_tool/') ||
        p.contains('/build/') ||
        p.contains('/.git/'))
      continue;
    out.add(p);
  }
  out.sort();
  return out;
}

class UlfCorpus {
  UlfCorpus([this.options = const UlfOptions()]) {
    hasher = UlfHasher(table, options);
  }
  final UlfOptions options;
  final NodeTable table = NodeTable();
  late final UlfHasher hasher;
  List<String> get canon => hasher.canon;
  final List<UlfFile> files = <UlfFile>[];
  int parseFailures = 0;

  /// Files not read: over the size cap ("skipped: too large").
  final List<String> skippedLarge = <String>[];
  int totalLines = 0;
  int totalBytes = 0;
  final Stopwatch parseWatch = Stopwatch();
  final Stopwatch hashWatch = Stopwatch();

  /// Forgets all files and nodes (buffers and the identifier table are kept), so one
  /// corpus can hash many files one after another with bounded memory.
  void clear() {
    table.clear();
    files.clear();
    totalLines = 0;
    totalBytes = 0;
  }

  /// Adds every file under [root]. [repeat] re-adds the same sources (scale tests).
  void addRoot(
    String root, {
    bool lib = false,
    int repeat = 1,
    int maxFileBytes = 4 * 1024 * 1024,
  }) {
    final list = <String>[];
    for (final f in listDartFiles(root)) {
      try {
        if (File(f).lengthSync() > maxFileBytes) {
          skippedLarge.add(f);
          continue;
        }
      } on Object {
        continue;
      }
      list.add(f);
    }
    for (var r = 0; r < repeat; r++) {
      for (final f in list) {
        addFile(f, File(f).readAsStringSync(), lib: lib);
      }
    }
  }

  void addFile(String path, String source, {bool lib = false}) {
    // A flat 10k-term `a+a+...` chain is 10k AST levels deep: the recursive hasher would overflow.
    if (nestingProblem(source) != null) {
      parseFailures++;
      return;
    }
    parseWatch.start();
    final res = parseString(
      content: source,
      path: path,
      throwIfDiagnostics: false,
      featureSet: FeatureSet.latestLanguageVersion(),
    );
    parseWatch.stop();
    if (res.errors.isNotEmpty && res.unit.declarations.isEmpty) {
      parseFailures++;
      return;
    }
    totalBytes += source.length;
    final ls = Int32List.fromList(res.lineInfo.lineStarts);
    totalLines += ls.length;
    final fid = files.length;
    hashWatch.start();
    final from = hasher.addUnit(
      res.unit,
      fileId: fid,
      source: source,
      lib: lib,
    );
    hashWatch.stop();
    files.add(UlfFile(path, lib, ls, from, table.length));
  }

  String snippet(int node, {int maxLen = 160}) {
    final f = files[table.file[node]];
    final src = File(f.path).readAsStringSync();
    var s = src.substring(
      table.start[node],
      table.end[node].clamp(0, src.length),
    );
    s = s.replaceAll(RegExp(r'\s+'), ' ');
    return s.length > maxLen ? '${s.substring(0, maxLen)}...' : s;
  }

  String where(int node) {
    final f = files[table.file[node]];
    return '${f.path}:${f.lineOf(table.start[node])}-${f.lineOf(table.end[node])}';
  }
}
