/// `saropa_scan heatmap`: self-contained HTML treemap of replaceable code.
library;

import 'package:args/args.dart';
import 'package:path/path.dart' as p;

import '../runner_api.dart';
import '../wow/common.dart' as w;
import '../wow/heatmap.dart';
import 'wow_support.dart';
import '../state_dir.dart';

/// `saropa_scan heatmap [path] [--output f.html]`.
class HeatmapCommand implements SubcommandRunner {
  @override
  String get name => 'heatmap';
  @override
  String get description =>
      'HTML treemap of the project: area = lines, red = replaceable code';

  @override
  void configure(ArgParser parser) {
    parser
      ..addFlag('help', abbr: 'h', negatable: false)
      ..addOption(
        'output',
        abbr: 'o',
        defaultsTo: '$stateDirName/heatmap.html',
        help: 'HTML file to write (relative to the project root)',
      )
      ..addOption('title', defaultsTo: 'saropa_scan heatmap')
      ..addFlag(
        'json',
        negatable: false,
        help: 'Print a JSON summary instead of text',
      );
    addRootOption(parser);
  }

  @override
  Future<int> run(ArgResults args, RunContext c) async {
    final String root = rootOf(args, c);
    final String? target = targetPath(args);
    final WowScan scan = await scanProject(
      c,
      root: root,
      paths: <String>[if (target != null && !p.equals(target, root)) target],
    );
    if (scan.cancelCode != null) return scan.cancelCode!;

    final Map<String, String> sources = readSources(
      root,
      projectDartFiles(root, configFor(root, c), useGitignore: c.useGitignore),
    );
    final Map<String, int> loc = <String, int>{
      for (final MapEntry<String, String> e in sources.entries)
        e.key: lineCount(e.value),
    };
    final String html = renderHeatmapHtml(
      loc,
      scan.findings,
      // WHY: ArgResults typed accessor instead of a raw `args['k'] as T` cast (require_null_safe_json_access).
      title: args.option('title') ?? '',
    );
    final String out = userOutput(root, args.option('output') ?? '');
    writeText(out, html);

    final int total = loc.values.fold(0, (int a, int b) => a + b);
    final int replaceable = scan.findings.where(w.isReplaceable).length;
    if (args['json'] == true) {
      c.out.writeln(
        prettyJson.convert(<String, dynamic>{
          'version': 1,
          'output': out,
          'files': loc.length,
          'loc': total,
          'replaceableFindings': replaceable,
        }),
      );
    } else {
      c.out.writeln(
        'Heatmap for ${loc.length} file(s), $total LOC, $replaceable replaceable finding(s) written to $out',
      );
    }
    return 0;
  }
}
