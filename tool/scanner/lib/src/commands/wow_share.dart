/// `saropa_scan share export|rank`: anonymous, hash-only reverse suggestions.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:args/args.dart';
import 'package:path/path.dart' as p;

import '../runner_api.dart';
import '../wow/reverse_suggest.dart';
import 'wow_support.dart';
import '../state_dir.dart';
import '../json_access.dart';

/// Reads (or creates) the per-user pepper: 32 random bytes, hex, mode 0600.
/// Stored in the user's home (`~/.saropa_scan/share_pepper`) unless
/// [pepperFile] is given; if the home is not writable, under [root].
String loadOrCreatePepper({String? pepperFile, required String root}) {
  final List<File> candidates = <File>[
    if (pepperFile != null)
      File(pepperFile)
    else ...<File>[
      if ((Platform.environment['HOME'] ??
              Platform.environment['USERPROFILE']) !=
          null)
        File(
          p.join(
            (Platform.environment['HOME'] ??
                Platform.environment['USERPROFILE'])!,
            // User-home pepper is NOT project state: it keeps its original
            // `~/.saropa_scan` location (only the per-project dir moved).
            '.saropa_scan',
            'share_pepper',
          ),
        ),
      if (stateUsable(root, 'share_pepper'))
        File(p.join(root, stateDirName, 'share_pepper')),
    ],
  ];
  for (final File f in candidates) {
    try {
      if (f.existsSync()) {
        final String v = f.readAsStringSync().trim();
        if (RegExp(r'^[0-9a-f]{64}$').hasMatch(v)) return v;
      }
    } on FileSystemException {
      continue;
    }
  }
  final Random r = Random.secure();
  final String pepper = List<String>.generate(
    32,
    (int _) => r.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
  for (final File f in candidates) {
    try {
      f.parent.createSync(recursive: true);
      f.writeAsStringSync('$pepper\n');
      if (!Platform.isWindows)
        Process.runSync('chmod', <String>['600', f.path]);
      return pepper;
    } on FileSystemException {
      continue;
    }
  }
  return pepper; // unwritable everywhere: usable for this run only
}

/// `saropa_scan share export|rank`.
class ShareCommand implements SubcommandRunner {
  @override
  String get name => 'share';
  @override
  String get description =>
      'share export: write an anonymous hash-only summary of repeated code; share rank: rank utils worth adding across repos';

  @override
  void configure(ArgParser parser) {
    parser
      ..addFlag('help', abbr: 'h', negatable: false)
      ..addFlag(
        'json',
        negatable: false,
        help: 'Print a JSON document instead of text',
      )
      ..addOption(
        'output',
        abbr: 'o',
        help:
            'export: file to write (default .saropa/scan/share.json). Nothing is ever uploaded',
      )
      ..addFlag(
        'preview',
        negatable: false,
        help: 'export: show exactly what would be written, write nothing',
      )
      ..addOption(
        'repo-name',
        help:
            'export: repository name used only as input to the (unlinkable) repo id; default: project directory name',
      )
      ..addOption(
        'pepper-file',
        help:
            'export: file holding your private pepper (created if missing; default ~/.saropa_scan/share_pepper)',
      )
      ..addOption(
        'from-findings',
        help:
            'export: duplicate findings JSON (default: run the duplicate scan)',
      )
      ..addOption(
        'k',
        defaultsTo: '$kAnonymityMin',
        help:
            'rank: reveal a hash only when at least this many distinct repos share it (minimum $kAnonymityMin)',
      )
      ..addOption(
        'limit',
        defaultsTo: '20',
        help: 'rank: number of candidates to list',
      )
      ..addOption(
        'local-findings',
        help:
            'rank: your own duplicate findings JSON, used to show readable snippets for hashes you also have',
      );
    addRootOption(parser);
  }

  @override
  Future<int> run(ArgResults args, RunContext c) async {
    final String sub = args.rest.isEmpty ? '' : args.rest.first;
    switch (sub) {
      case 'export':
        return _export(args, c);
      case 'rank':
        return _rank(args, c);
      default:
        c.err.writeln(
          'Usage: saropa_scan share <export|rank> [options]\n'
          '  share export                  Write an anonymous summary (hashes and counts only; no code, paths or names)\n'
          '  share rank <share.json ...>   Combine summaries from several repos; only code seen in >= $kAnonymityMin repos is shown',
        );
        return 2;
    }
  }

  Future<int> _export(ArgResults args, RunContext c) async {
    final String root = rootOf(args, c);
    final String? from = args['from-findings'] as String?;
    final List<Map<String, dynamic>> findings = from != null
        ? parseFindingsText(File(from).readAsStringSync())
        : await findDuplicates(c, root: root);
    if (c.cancel?.isCancelled ?? false)
      return c.cancel!.reason == 'SIGINT' ? 130 : 143;
    final String pepper = loadOrCreatePepper(
      pepperFile: args['pepper-file'] as String?,
      root: root,
    );
    final Map<String, dynamic> share = exportShareV2(
      findings,
      repoName: (args['repo-name'] as String?) ?? p.basename(root),
      pepper: pepper,
    );
    // WHY: typed reader (json_access) instead of a raw literal-key cast; wrong/missing key -> FormatException, not TypeError.
    final List<dynamic> entries = jsonReq<List<dynamic>>(share, 'entries');
    final String text = shareText(share);
    final String path = userOutput(
      root,
      (args['output'] as String?) ?? '$stateDirName/share.json',
    );
    final bool preview = args['preview'] == true;
    if (!preview) writeText(path, '$text\n');
    if (args['json'] == true) {
      c.out.writeln(
        prettyJson.convert(<String, dynamic>{
          'version': 1,
          'hashes': entries.length,
          'written': preview ? null : path,
          'share': share,
        }),
      );
    } else {
      c.out.writeln(
        '${entries.length} repeated-code hash(es); fields per hash: hash, occurrences, files, loc (rounded). No source, paths, snippets or repository name.',
      );
      if (preview) {
        c.out.writeln(text);
      } else {
        c.out.writeln(
          'Written to $path. Nothing was uploaded; send the file to whoever aggregates the ranking.',
        );
      }
    }
    return 0;
  }

  Future<int> _rank(ArgResults args, RunContext c) async {
    final List<String> files = args.rest.skip(1).toList();
    if (files.isEmpty) {
      c.err.writeln(
        'Usage: saropa_scan share rank <share.json> <share.json> ...',
      );
      return 2;
    }
    final int? k = int.tryParse(args.option('k') ?? '');
    if (k == null || k < kAnonymityMin) {
      c.err.writeln(
        '--k must be an integer >= $kAnonymityMin (a smaller group would let a hash be tied to individual repositories).',
      );
      return 2;
    }
    final List<Map<String, dynamic>> shares = <Map<String, dynamic>>[];
    for (final String f in files) {
      try {
        final Object? j = jsonDecode(File(f).readAsStringSync());
        shares.add(j is Map<String, dynamic> ? j : <String, dynamic>{});
      } on Object {
        shares.add(<String, dynamic>{});
      }
    }
    final String? local = args['local-findings'] as String?;
    final ShareRanking r = rankShares(
      shares,
      k: k,
      localFindings: local == null
          ? const <Map<String, dynamic>>[]
          : parseFindingsText(File(local).readAsStringSync()),
    );
    final int limit = int.tryParse(args.option('limit') ?? '') ?? 20;
    if (args['json'] == true) {
      c.out.writeln(
        prettyJson.convert(<String, dynamic>{
          'version': 1,
          'repos': r.repos,
          'k': k,
          'withheld': r.withheld,
          'rejected': r.rejected,
          'candidates': <dynamic>[
            for (final UtilCandidate u in r.candidates.take(limit)) u.toJson(),
          ],
        }),
      );
    } else {
      c.out.writeln(
        '${r.repos} repo summaries accepted${r.rejected.isEmpty ? '' : ', ${r.rejected.length} rejected (${r.rejected.toSet().join(', ')})'}; '
        '${r.withheld} hash(es) seen in fewer than $k repos are not shown.',
      );
      if (r.candidates.isEmpty) {
        c.out.writeln('No code is shared by at least $k repositories yet.');
      } else {
        c.out.write(renderCandidates(r.candidates, limit: limit));
      }
    }
    return r.candidates.isEmpty ? 1 : 0;
  }
}
