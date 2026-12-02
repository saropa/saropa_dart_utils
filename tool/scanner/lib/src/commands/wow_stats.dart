/// `saropa_scan stats`: adoption score, trend and impact estimate.
library;

import 'dart:io';

import 'package:args/args.dart';
import 'package:path/path.dart' as p;

// Sorted: '../round_to' sorts before '../runner_api' ('o' < 'u').
import '../round_to.dart'; // roundTo: tryParse-based rounding (replaces double.parse)
import '../runner_api.dart';
import '../wow/adoption_score.dart';
import '../wow/impact.dart';
import 'wow_support.dart';

/// Colour band for an adoption percentage (shields.io colour names).
String badgeColor(double? percent) {
  if (percent == null) return 'lightgrey';
  if (percent >= 80) return 'brightgreen';
  if (percent >= 60) return 'green';
  if (percent >= 40) return 'yellow';
  if (percent >= 20) return 'orange';
  return 'red';
}

/// Badge message, e.g. `42%` or `n/a`.
String badgeMessage(double? percent) =>
    percent == null ? 'n/a' : '${percent.round()}%';

const Map<String, String> _hex = <String, String>{
  'brightgreen': '#4c1',
  'green': '#97ca00',
  'yellow': '#dfb317',
  'orange': '#fe7d37',
  'red': '#e05d44',
  'lightgrey': '#9f9f9f',
};

/// shields.io endpoint JSON (`https://img.shields.io/endpoint?url=...`).
Map<String, dynamic> badgeJson(
  double? percent, {
  String label = 'saropa adoption',
}) => <String, dynamic>{
  'schemaVersion': 1,
  'label': label,
  'message': badgeMessage(percent),
  'color': badgeColor(percent),
};

String _xml(String s) => s
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;');

/// Flat shields-style SVG badge.
String badgeSvg(double? percent, {String label = 'saropa adoption'}) {
  final String msg = badgeMessage(percent);
  final int lw = label.length * 6 + 12;
  final int mw = msg.length * 7 + 12;
  final int w = lw + mw;
  final String color = _hex[badgeColor(percent)]!;
  return '<svg xmlns="http://www.w3.org/2000/svg" width="$w" height="20" role="img" aria-label="${_xml(label)}: ${_xml(msg)}">'
      '<title>${_xml(label)}: ${_xml(msg)}</title>'
      '<rect width="$lw" height="20" fill="#555"/><rect x="$lw" width="$mw" height="20" fill="$color"/>'
      '<g fill="#fff" text-anchor="middle" font-family="Verdana,Geneva,DejaVu Sans,sans-serif" font-size="11">'
      '<text x="${lw / 2}" y="14">${_xml(label)}</text><text x="${lw + mw / 2}" y="14">${_xml(msg)}</text></g></svg>\n';
}

/// `saropa_scan stats [path]`.
class StatsCommand implements SubcommandRunner {
  @override
  String get name => 'stats';
  @override
  String get description =>
      'Utils adoption score per file and package, trend and impact estimate';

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
        'badge',
        help: 'Write a README badge: *.svg = SVG, anything else = shields.io endpoint JSON',
      )
      ..addOption(
        'top',
        defaultsTo: '5',
        help: 'How many lowest-adoption packages and files to list',
      )
      ..addOption(
        'min-adoption',
        help: 'Exit 1 when overall adoption is below this percentage',
      )
      ..addOption(
        'files-from',
        help: 'Only measure the files listed in this file (one per line, - = stdin)',
      )
      ..addFlag(
        'record',
        defaultsTo: true,
        help: 'Append this run to .saropa_scan/history for the trend',
      )
      ..addFlag(
        'history',
        negatable: false,
        help: 'List the recorded trend and exit',
      );
    addRootOption(parser);
  }

  @override
  Future<int> run(ArgResults args, RunContext c) async {
    final String root = rootOf(args, c);
    final bool json = args['json'] == true;

    if (args['history'] == true) {
      final List<TrendPoint> t = loadAdoptionTrend(root);
      if (json) {
        c.out.writeln(
          prettyJson.convert(<String, dynamic>{
            'trend': <dynamic>[
              for (final TrendPoint x in t)
                <String, dynamic>{
                  'timestamp': x.timestamp,
                  'percent': x.percent,
                  'delta': x.delta,
                },
            ],
          }),
        );
      } else if (t.isEmpty) {
        c.out.writeln(
          'No adoption history yet. Run `saropa_scan stats` to record the first point.',
        );
      } else {
        for (final TrendPoint x in t) {
          final String d = x.delta == null
              ? ''
              : '  (${x.delta! >= 0 ? '+' : ''}${x.delta!.toStringAsFixed(1)})';
          c.out.writeln(
            '${x.timestamp}  ${x.percent == null ? 'n/a' : '${x.percent!.toStringAsFixed(1)}%'}$d',
          );
        }
      }
      return 0;
    }

    // WHY: ArgResults typed accessor instead of a raw `args['k'] as T` cast (require_null_safe_json_access).
    final int top = int.tryParse(args.option('top') ?? '') ?? 5;
    final String? minStr = args['min-adoption'] as String?;
    final double? minAdoption = minStr == null ? null : double.tryParse(minStr);
    if (minStr != null && minAdoption == null)
      throw FormatException('--min-adoption must be a number, got "$minStr"');

    final String? target = targetPath(args);
    final String? from = args['files-from'] as String?;
    final List<String> paths = <String>[
      if (from != null)
        ...readFilesFrom(from, root)
      else if (target != null && !p.equals(target, root))
        target,
    ];
    final WowScan scan = await scanProject(c, root: root, paths: paths);
    if (scan.cancelCode != null) return scan.cancelCode!;

    final cfg = configFor(root, c);
    final Set<String> members = catalogMemberNames(c.catalog);
    final List<String> files = from != null
        ? <String>[
            for (final String f in paths)
              p.relative(f, from: root).replaceAll(r'\', '/'),
          ]
        : projectDartFiles(root, cfg, useGitignore: c.useGitignore);
    final Map<String, String> sources = readSources(root, files);
    final Map<String, int> adopted = <String, int>{
      for (final MapEntry<String, String> e in sources.entries)
        e.key: countUtilUsages(e.value, members),
    }..removeWhere((String _, int v) => v == 0);

    final AdoptionReport report = computeAdoption(scan.findings, adopted);
    final List<TrendPoint> before = loadAdoptionTrend(root);
    double? prev;
    for (final TrendPoint t in before) {
      if (t.percent != null) prev = t.percent;
    }
    final double? now = report.overall.percent;
    final double? delta = (now != null && prev != null) ? now - prev : null;

    final Impact all = totalImpact(scan.findings);
    final Impact safe = totalImpact(scan.findings, safeOnly: true);

    if (args['record'] == true && !(from != null)) {
      try {
        appendAdoptionHistory(root, report);
      } on FileSystemException catch (e) {
        c.err.writeln('warning: could not record history: ${e.message}');
      }
    }
    final String? badge = args['badge'] as String?;
    if (badge != null) {
      final String path = userOutput(root, badge);
      writeText(
        path,
        path.toLowerCase().endsWith('.svg')
            ? badgeSvg(now)
            : '${prettyJson.convert(badgeJson(now))}\n',
      );
    }

    List<MapEntry<String, AdoptionScore>> lowest(Map<String, AdoptionScore> m) {
      final List<MapEntry<String, AdoptionScore>> l =
          m.entries
              .where(
                (MapEntry<String, AdoptionScore> e) => e.value.percent != null,
              )
              .toList()
            ..sort((
              MapEntry<String, AdoptionScore> a,
              MapEntry<String, AdoptionScore> b,
            ) {
              final int k = a.value.percent!.compareTo(b.value.percent!);
              return k != 0
                  ? k
                  : b.value.replaceable.compareTo(a.value.replaceable);
            });
      return l.take(top).toList();
    }

    final bool belowMin = minAdoption != null && (now ?? 0) < minAdoption;
    final int code = belowMin ? 1 : 0;

    if (json) {
      c.out.writeln(
        prettyJson.convert(<String, dynamic>{
          'version': 1,
          'root': root,
          'filesScanned': scan.filesScanned,
          ...report.toJson(),
          'deltaVsLast': delta == null
              ? null
              : roundTo(delta, 1),
          'trend': <dynamic>[
            for (final TrendPoint t in before)
              <String, dynamic>{
                'timestamp': t.timestamp,
                'percent': t.percent,
                'delta': t.delta,
              },
          ],
          'impact': <String, dynamic>{
            'all': all.toJson(),
            'safeOnly': safe.toJson(),
            'estimate': true,
          },
          if (badge != null) 'badge': userOutput(root, badge),
          'exitCode': code,
        }),
      );
      return code;
    }

    final String ds = delta == null
        ? ''
        : ' (${delta >= 0 ? '+' : ''}${delta.toStringAsFixed(1)} vs last run)';
    c.out.writeln(
      now == null
          ? 'Adoption n/a (no util usages or replaceable code found)'
          : 'Adoption ${now.toStringAsFixed(1)}%$ds  [${report.overall.adopted} adopted, ${report.overall.replaceable} still replaceable]',
    );
    c.out.writeln(
      'Impact if every finding were applied (estimate): '
      '${all.locSaved} lines, ${all.complexityRemoved} decision points, ~${all.minutesSaved.round()} min; '
      'safe fixes alone: ${safe.locSaved} lines, ~${safe.minutesSaved.round()} min.',
    );
    final List<MapEntry<String, AdoptionScore>> lp = lowest(report.perPackage);
    if (lp.isNotEmpty) {
      c.out.writeln('Lowest adoption by package:');
      for (final MapEntry<String, AdoptionScore> e in lp) {
        c.out.writeln(
          '  ${e.value.percent!.toStringAsFixed(1).padLeft(5)}%  ${e.key}  (${e.value.adopted} adopted, ${e.value.replaceable} replaceable)',
        );
      }
    }
    final List<MapEntry<String, AdoptionScore>> lf = lowest(report.perFile);
    if (lf.isNotEmpty) {
      c.out.writeln('Lowest adoption by file:');
      for (final MapEntry<String, AdoptionScore> e in lf) {
        c.out.writeln(
          '  ${e.value.percent!.toStringAsFixed(1).padLeft(5)}%  ${e.key}  (${e.value.adopted} adopted, ${e.value.replaceable} replaceable)',
        );
      }
    }
    if (before.isNotEmpty) {
      c.out.writeln(
        'Trend: ${[for (final TrendPoint t in before.reversed.take(5).toList().reversed) t.percent == null ? 'n/a' : '${t.percent!.toStringAsFixed(1)}%'].join(' -> ')}'
        '${now == null ? '' : ' -> ${now.toStringAsFixed(1)}%'}',
      );
    }
    if (badge != null)
      c.out.writeln('Badge written to ${userOutput(root, badge)}');
    if (belowMin)
      c.err.writeln(
        'Adoption is below --min-adoption ${minAdoption.toStringAsFixed(1)}%.',
      );
    return code;
  }
}
