/// `saropa_scan helpers`: local helper functions that reimplement a util.
library;

import 'package:args/args.dart';
import 'package:path/path.dart' as p;

import '../runner_api.dart';
import '../wow/redundant_helpers.dart';
import 'wow_support.dart';
import '../json_access.dart';

/// `saropa_scan helpers [path] [--output findings.json]`.
class HelpersCommand implements SubcommandRunner {
  @override
  String get name => 'helpers';
  @override
  String get description =>
      'Find project-local helpers that reimplement a util (delete the helper, redirect its callers)';

  @override
  void configure(ArgParser parser) {
    parser
      ..addFlag('help', abbr: 'h', negatable: false)
      ..addFlag(
        'json',
        negatable: false,
        help:
            'Print the findings as contract JSON (feed it to `fix --from-findings`)',
      )
      ..addOption(
        'output',
        abbr: 'o',
        help:
            'Write the contract JSON findings to this file instead of printing a report',
      );
    addRootOption(parser);
  }

  @override
  Future<int> run(ArgResults args, RunContext c) async {
    final String root = rootOf(args, c);
    final String? target = targetPath(args);
    final Set<String> only = <String>{};
    if (target != null && !p.equals(target, root)) {
      final String rel = p.relative(target, from: root).replaceAll(r'\', '/');
      only.add(rel);
    }
    final List<String> all = projectDartFiles(
      root,
      configFor(root, c),
      useGitignore: c.useGitignore,
    );
    // Callers anywhere in the project must be seen, even when only a
    // sub-path is being reported.
    final Map<String, String> sources = readSources(root, all);
    List<Map<String, dynamic>> findings = findRedundantHelpers(sources);
    if (only.isNotEmpty) {
      findings = <Map<String, dynamic>>[
        for (final Map<String, dynamic> f in findings)
          if (only.any(
            (String o) => f['file'] == o || '${f['file']}'.startsWith('$o/'),
          ))
            f,
      ];
    }
    // Review tier: a deletion plus call-site rewrites always needs a human look.
    for (final Map<String, dynamic> f in findings) {
      // WHY: typed reader (json_access) instead of a raw literal-key cast; wrong/missing key -> FormatException, not TypeError.
      jsonReq<Map<String, dynamic>>(f, 'fix')['safety'] = 'review';
    }
    final Map<String, dynamic> doc = findingsDocument(
      findings,
      root: root,
      filesScanned: sources.length,
    );

    final String? out = args['output'] as String?;
    if (out != null) {
      final String path = userOutput(root, out);
      writeText(path, '${prettyJson.convert(doc)}\n');
      c.out.writeln('${findings.length} redundant helper(s) written to $path');
    } else if (args['json'] == true) {
      c.out.writeln(prettyJson.convert(doc));
    } else if (findings.isEmpty) {
      c.out.writeln('No redundant helpers found in ${sources.length} file(s).');
    } else {
      for (final Map<String, dynamic> f in findings) {
        final Map<dynamic, dynamic> r =
            jsonReq<Map<dynamic, dynamic>>(f, 'range');
        final int unredirected = (f['unredirectedUses'] as int?) ?? 0;
        c.out.writeln(
          '${f['file']}:${r['startLine']}: ${f['message']}'
          '${unredirected > 0 ? ' $unredirected use(s) cannot be redirected automatically.' : ''}',
        );
      }
      c.out.writeln(
        '${findings.length} redundant helper(s). Save with --output findings.json to apply them with fix.',
      );
    }
    return findings.isEmpty ? 0 : 1;
  }
}
