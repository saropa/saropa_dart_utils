/// `saropa_scan search <query>`: find a util by describing what you want.
library;

import 'dart:io';

import 'package:args/args.dart';
import 'package:path/path.dart' as p;

// Sorted: '../round_to' sorts before '../runner_api' ('o' < 'u').
import '../round_to.dart'; // roundTo: tryParse-based rounding (replaces double.parse)
import '../runner_api.dart';
import '../wow/intent_search.dart';
import 'wow_support.dart';

/// Finds CAPABILITIES.md next to [root], its ancestors, or the working directory's ancestors.
String? findCapabilities(String root) {
  for (final String start in <String>[root, Directory.current.path]) {
    String dir = p.normalize(p.absolute(start));
    while (true) {
      final File f = File(p.join(dir, 'CAPABILITIES.md'));
      if (f.existsSync()) return f.path;
      final String parent = p.dirname(dir);
      if (parent == dir) break;
      dir = parent;
    }
  }
  return null;
}

/// `saropa_scan search <query...> [--top N]`.
class SearchCommand implements SubcommandRunner {
  @override
  String get name => 'search';
  @override
  String get description =>
      'Find a util by intent, e.g. `search trim and null if empty`';

  @override
  void configure(ArgParser parser) {
    parser
      ..addFlag('help', abbr: 'h', negatable: false)
      ..addFlag(
        'json',
        negatable: false,
        help: 'Print a JSON document instead of text',
      )
      ..addOption('top', abbr: 'n', defaultsTo: '5', help: 'Number of results')
      ..addOption(
        'capabilities',
        help: 'Path to CAPABILITIES.md (default: searched for upwards)',
      );
    addRootOption(parser);
  }

  @override
  Future<int> run(ArgResults args, RunContext c) async {
    final String query = args.rest.join(' ').trim();
    if (query.isEmpty) {
      c.err.writeln(
        'Usage: saropa_scan search <what you want to do>   e.g. search "trim and null if empty"',
      );
      return 2;
    }
    // WHY: ArgResults typed accessor instead of a raw `args['k'] as T` cast (require_null_safe_json_access).
    final int top = int.tryParse(args.option('top') ?? '') ?? 5;
    if (top < 1)
      throw const FormatException('--top must be a positive integer');
    final String? path =
        (args['capabilities'] as String?) ?? findCapabilities(rootOf(args, c));
    if (path == null || !File(path).existsSync()) {
      c.err.writeln('CAPABILITIES.md not found. Pass --capabilities <file>.');
      return 2;
    }
    final IntentIndex index = IntentIndex(
      parseCapabilities(File(path).readAsStringSync()),
    );
    final List<SearchHit> hits = index.search(query, k: top);
    if (args['json'] == true) {
      c.out.writeln(
        prettyJson.convert(<String, dynamic>{
          'version': 1,
          'query': query,
          'results': <dynamic>[
            for (final SearchHit h in hits)
              <String, dynamic>{
                'symbol': h.doc.symbol,
                'kind': h.doc.kind,
                'description': h.doc.description,
                'path': h.doc.path,
                'import': h.doc.importLine,
                'score': roundTo(h.score, 3),
              },
          ],
        }),
      );
    } else if (hits.isEmpty) {
      c.out.writeln('No util matches "$query".');
    } else {
      int i = 1;
      for (final SearchHit h in hits) {
        c.out.writeln(
          '${i++}. ${h.doc.symbol} (${h.doc.kind})  ${h.doc.description}\n   ${h.doc.importLine}',
        );
      }
    }
    return hits.isEmpty ? 1 : 0;
  }
}
