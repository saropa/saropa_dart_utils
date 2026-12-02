/// `saropa_scan ulf action [path]`: Unified Logic Fingerprint prototype.
///
///   ulf index   (path)            build the index (project + saropa_dart_utils lib corpus)
///   ulf stats   (path)            node counts per level, bucket distribution, dedup ratio, time, RSS
///   ulf lookup  file:line         node tree under that line + every other occurrence per level
///   ulf dupes   (path)            maximal repeated subtrees  [--level L1] [--min-tokens N]
///   ulf libmatch (path)           project nodes equal to a library member body (+ hole bindings)
///   ulf fuzzy   (path)            MinHash/LSH near-miss layer
///   ulf collide (path)            canonical-text vs hash collision guard
///   ulf hit | scaling             experiments
library;

import 'dart:io';

import 'package:args/args.dart';
import 'package:path/path.dart' as p;

import '../runner_api.dart';
import '../ulf/node_table.dart';
import '../ulf/ulf_bench.dart';
import '../ulf/ulf_corpus.dart';
import '../ulf/ulf_fuzzy.dart';
import '../ulf/ulf_index.dart';
import '../ulf/ulf_options.dart';

class UlfCommand implements SubcommandRunner {
  @override
  String get name => 'ulf';

  @override
  String get description =>
      'Unified Logic Fingerprint prototype (index|stats|lookup|dupes|libmatch|fuzzy|collide|hit|scaling)';

  @override
  void configure(ArgParser parser) {
    parser
      ..addFlag('help', abbr: 'h', negatable: false)
      ..addOption(
        'lib',
        help:
            'saropa_dart_utils lib/ directory used as the library corpus (auto-detected)',
      )
      ..addFlag(
        'no-lib',
        negatable: false,
        help: 'Do not index the library corpus',
      )
      ..addOption(
        'level',
        defaultsTo: 'L1',
        help:
            'Abstraction level: L0 exact, L1 alpha+holes, L2 +literals, L3 shape, all',
      )
      ..addOption(
        'min-tokens',
        defaultsTo: '12',
        help: 'Smallest node (meaningful tokens) to report',
      )
      ..addOption(
        'top',
        defaultsTo: '10',
        help: 'How many groups/matches to print',
      )
      ..addOption(
        'occ',
        defaultsTo: '4',
        help: 'dupes: occurrences printed per group',
      )
      ..addOption(
        'window',
        defaultsTo: '10',
        help: 'Longest statement window recorded',
      )
      ..addOption(
        'repeat',
        defaultsTo: '1',
        help: 'Index the project N times (scale test)',
      )
      ..addOption(
        'members',
        defaultsTo: '150',
        help: 'ulf hit: sampled library members',
      )
      ..addFlag(
        'all-nodes',
        negatable: false,
        help: 'libmatch: keep nested sub-matches too',
      )
      ..addFlag(
        'stateful',
        negatable: false,
        help: 'libmatch: also match members whose body reads instance fields',
      )
      ..addFlag(
        'include-lib',
        negatable: false,
        help: 'dupes: also report occurrences inside the library corpus',
      );
  }

  @override
  Future<int> run(ArgResults args, RunContext c) async {
    if (args['help'] == true || args.rest.isEmpty) {
      c.out.writeln(description);
      c.out.writeln(configureUsage());
      return args.rest.isEmpty ? 2 : 0;
    }
    final action = args.rest.first;
    final target = args.rest.length > 1 ? args.rest[1] : c.root;
    final libDir = _findLib(args['lib'] as String?);
    switch (action) {
      case 'scaling':
        c.out.write(runScaling());
        return 0;
      case 'hit':
        if (libDir == null)
          throw const FormatException(
            'library lib/ directory not found; pass --lib',
          );
        c.out.write(
          runHitBench(libDir, n: _intOpt(args.option('members'), 'members')),
        );
        return 0;
    }
    final fuzzy = action == 'fuzzy';
    final opts = UlfOptions(
      fuzzy: fuzzy,
      debugCanon: action == 'collide',
      window: _intOpt(args.option('window'), 'window'),
    );
    final corpus = UlfCorpus(opts);
    String proj = target;
    int? lookupLine;
    if (action == 'lookup') {
      final m = RegExp(r'^(.*):(\d+)$').firstMatch(target);
      if (m == null)
        throw const FormatException('usage: ulf lookup <file>:<line>');
      // tryParse: overflowing line digits are a usage error, not a crash.
      lookupLine = int.tryParse(m.group(2) ?? '');
      if (lookupLine == null) {
        throw const FormatException('usage: ulf lookup <file>:<line>');
      }
      proj = m.group(1)!;
    }
    var projAbs = p.normalize(p.absolute(proj));
    final isLookup = action == 'lookup';
    var projDir = isLookup ? _projectDirOf(projAbs) : projAbs;
    final sameAsLib = libDir != null &&
        p.equals(p.canonicalize(projDir), p.canonicalize(libDir));
    final repeat = _intOpt(args.option('repeat'), 'repeat');
    if (libDir != null && args['no-lib'] != true && !sameAsLib)
      corpus.addRoot(libDir, lib: true);
    final libFiles = corpus.files.length;
    final libNodes = corpus.table.length;
    if (Directory(projDir).existsSync() &&
        Directory(p.join(projDir, 'lib')).existsSync() &&
        !isLookup) {
      // a package root: index lib/ only (mirrors what scan/dupes analyse)
      projDir = p.join(projDir, 'lib');
    }
    corpus.addRoot(projDir, repeat: repeat, maxFileBytes: c.maxFileBytes);
    for (final f in corpus.skippedLarge) {
      c.err.writeln(
        '$f: skipped: too large (over ${c.maxFileBytes} bytes; see --max-file-bytes)',
      );
    }
    final ix = UlfIndex(corpus);
    final level = _level(args.option('level') ?? 'L1');
    final minTok = _intOpt(args.option('min-tokens'), 'min-tokens');
    final top = _intOpt(args.option('top'), 'top');
    switch (action) {
      case 'index':
        c.out.writeln(
          'indexed library files=$libFiles nodes=$libNodes, project files=${corpus.files.length - libFiles} '
          'nodes=${corpus.table.length - libNodes}, library members=${corpus.hasher.members.length}',
        );
        c.out.write(ix.stats(title: 'ULF'));
        return 0;
      case 'stats':
        c.out.write(ix.stats());
        return 0;
      case 'lookup':
        final rel = p.isAbsolute(proj) ? proj : p.normalize(p.absolute(proj));
        c.out.write(ix.lookup(rel, lookupLine!));
        return 0;
      case 'dupes':
        final lv = level == -1 ? <int>[0, 1, 2, 3] : <int>[level];
        for (final l in lv) {
          final g = ix.dupes(
            l,
            minTokens: minTok,
            includeLib: args['include-lib'] == true,
          );
          var occ = 0;
          for (final x in g) {
            occ += x.occ.length;
          }
          c.out.writeln(
            '${kLevelNames[l]}: ${g.length} maximal repeated subtrees (min-tokens=$minTok), $occ occurrences',
          );
          for (final x in g.take(top)) {
            c.out.writeln(
              '  x${x.occ.length} tok=${x.tokens} ${corpus.hasher.kindName(corpus.table.kind[x.occ.first])}',
            );
            for (final o in x.occ.take(_intOpt(args.option('occ'), 'occ'))) {
              c.out.writeln('     ${corpus.where(o)}');
            }
            c.out.writeln('     ${corpus.snippet(x.occ.first, maxLen: 110)}');
          }
        }
        return 0;
      case 'libmatch':
        final lv = level == -1 ? <int>[1, 2, 3] : <int>[level];
        for (final l in lv) {
          final dropped = <String, int>{};
          final all = ix.libmatch(
            l,
            minTokens: minTok,
            allowStateful: args['stateful'] == true,
            dropped: dropped,
          );
          final ms = args['all-nodes'] == true ? all : ix.maximalOnly(all);
          final nodes = <int>{for (final m in ms) m.projNode};
          final rawNodes = <int>{for (final m in all) m.projNode}.length;
          final members = <String>{for (final m in ms) m.member.label};
          c.out.writeln(
            '${kLevelNames[l]}: ${nodes.length} project nodes (>= $minTok tokens) equal a library member body '
            '(${members.length} distinct members; $rawNodes before dropping nested sub-matches)',
          );
          if (dropped.isNotEmpty) c.out.writeln('  (filtered: $dropped)');
          for (final m in ms.take(top)) {
            c.out.writeln(
              '  ${corpus.where(m.projNode)}  ->  ${ix.proposeCall(m)}   [${m.member.label}]',
            );
            c.out.writeln('     ${corpus.snippet(m.projNode, maxLen: 110)}');
          }
        }
        return 0;
      case 'fuzzy':
        c.out.write(fuzzyReport(ix, fuzzyScan(ix)));
        return 0;
      case 'collide':
        c.out.write(_collide(corpus));
        return 0;
    }
    throw FormatException('unknown ulf action "$action"');
  }

  String configureUsage() =>
      'actions: index stats lookup dupes libmatch fuzzy collide hit scaling';
}

/// Parses a numeric CLI option. tryParse + FormatException so a bad value
/// (e.g. `--top abc`) is a clear usage error, same exception type as before.
int _intOpt(Object? raw, String name) {
  // WHY: '$raw' on null yields the string 'null', which hid a missing option
  // behind a misleading message; handle null explicitly and quote the raw
  // value so the usage error names both the option and what was supplied.
  if (raw == null) {
    throw FormatException('--$name expects an integer, got none');
  }
  return int.tryParse('$raw'.trim()) ??
      (throw FormatException('--$name expects an integer, got "$raw"', raw));
}

int _level(String s) {
  final t = s.toLowerCase();
  if (t == 'all') return -1;
  final n = int.tryParse(t.startsWith('l') ? t.substring(1) : t);
  if (n == null || n < 0 || n > 3)
    throw const FormatException('--level must be L0..L3 or all');
  return n;
}

String _projectDirOf(String file) {
  var d = p.dirname(file);
  while (true) {
    if (File(p.join(d, 'pubspec.yaml')).existsSync())
      return p.join(d, 'lib').isNotEmpty &&
              Directory(p.join(d, 'lib')).existsSync()
          ? p.join(d, 'lib')
          : d;
    final up = p.dirname(d);
    if (up == d) return p.dirname(file);
    d = up;
  }
}

String? _findLib(String? explicit) {
  if (explicit != null) return explicit;
  final env = Platform.environment['SAROPA_UTILS_LIB'];
  if (env != null && Directory(env).existsSync()) return env;
  final starts = <String>[
    p.dirname(Platform.script.toFilePath()),
    Directory.current.path,
  ];
  for (final s in starts) {
    var d = p.normalize(p.absolute(s));
    for (var i = 0; i < 6; i++) {
      final pub = File(p.join(d, 'pubspec.yaml'));
      if (pub.existsSync() &&
          pub.readAsStringSync().contains(
                RegExp(r'^name:\s*saropa_dart_utils', multiLine: true),
              ) &&
          Directory(p.join(d, 'lib')).existsSync()) {
        return p.join(d, 'lib');
      }
      d = p.dirname(d);
    }
  }
  return null;
}

String _collide(UlfCorpus c) {
  final t = c.table;
  final n = t.length;
  final sb = StringBuffer();
  for (final bits in <int>[128, 32, 24]) {
    final byHash = <String, String>{};
    final byCanon = <String, String>{};
    var coll = 0, nondet = 0;
    for (var i = 0; i < n; i++) {
      final lo = t.lo(i, 1), hi = t.hi(i, 1);
      final k = bits == 128 ? '$lo:$hi' : '${lo & ((1 << bits) - 1)}';
      final s = c.canon[i];
      final prev = byHash[k];
      if (prev != null && prev != s) coll++;
      byHash[k] = s;
      final pk = byCanon[s];
      if (pk != null && pk != k) nondet++;
      byCanon[s] = k;
    }
    sb.writeln(
      'collision guard @$bits bits (level L1, $n nodes): distinct canonical texts=${byCanon.length} '
      'distinct hashes=${byHash.length} collisions=$coll nondeterministic=$nondet',
    );
  }
  return sb.toString();
}

/// Keeps [kLevels] referenced for tooling.
const int ulfLevels = kLevels;
