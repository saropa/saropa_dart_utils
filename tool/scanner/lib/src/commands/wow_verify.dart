/// `saropa_scan verify-equivalence`: prove a replacement behaves like the
/// original on edge-case inputs by running a generated harness.
library;

import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:path/path.dart' as p;

import '../catalog/catalog.dart';
import '../runner_api.dart';
import '../wow/equivalence.dart';
import 'wow_support.dart';
import '../json_access.dart';

/// Locates a saropa_dart_utils checkout by walking up from [start].
String? findUtilsPackageRoot(String start) {
  String dir = p.normalize(p.absolute(start));
  while (true) {
    final File pub = File(p.join(dir, 'pubspec.yaml'));
    if (pub.existsSync() &&
        RegExp(
          r'^name:\s*saropa_dart_utils\s*$',
          multiLine: true,
        ).hasMatch(pub.readAsStringSync())) return dir;
    final String parent = p.dirname(dir);
    if (parent == dir) return null;
    dir = parent;
  }
}

/// `saropa_scan verify-equivalence (--rule id | --original e --replacement e) --allow-exec`.
class VerifyEquivalenceCommand implements SubcommandRunner {
  @override
  String get name => 'verify-equivalence';
  @override
  String get description =>
      'Check a rule or a snippet pair for behavioural equivalence (runs generated code; needs --allow-exec)';

  @override
  void configure(ArgParser parser) {
    parser
      ..addFlag('help', abbr: 'h', negatable: false)
      ..addFlag(
        'allow-exec',
        negatable: false,
        help:
            'REQUIRED. Allow running a generated Dart harness (scrubbed environment, killed on timeout; no network or filesystem isolation)',
      )
      ..addFlag(
        'json',
        negatable: false,
        help: 'Print a JSON result instead of text',
      )
      ..addOption(
        'rule',
        help: 'Catalog rule id to check (single-operand patterns only)',
      )
      ..addOption(
        'original',
        help: 'Snippet mode: the original expression, in terms of --param',
      )
      ..addOption(
        'replacement',
        help: 'Snippet mode: the replacement expression, in terms of --param',
      )
      ..addOption(
        'type',
        help: 'Parameter type (default: the rule receiver type, else String?)',
      )
      ..addOption(
        'param',
        defaultsTo: 'x',
        help: 'Parameter name used by the expressions',
      )
      ..addMultiOption(
        'sample',
        help:
            'Extra sample input as a Dart literal (repeatable); replaces the built-in edge cases',
      )
      ..addMultiOption(
        'import',
        help:
            'Extra import for the replacement: dart:core-family or package:saropa_dart_utils/... only',
      )
      ..addOption(
        'package-root',
        help:
            'saropa_dart_utils checkout used to resolve util imports (default: found above the working directory)',
      )
      ..addOption(
        'timeout',
        defaultsTo: '60',
        help: 'Seconds before the harness is killed',
      );
  }

  @override
  Future<int> run(ArgResults args, RunContext c) async {
    final bool json = args['json'] == true;
    if (args['allow-exec'] != true) {
      c.err.writeln(
        'verify-equivalence generates and runs Dart code, so it is off by default.\n'
        'Re-run with --allow-exec to proceed.',
      );
      return 2;
    }
    final String? ruleId = args['rule'] as String?;
    String? original = args['original'] as String?;
    String? replacement = args['replacement'] as String?;
    String type = (args['type'] as String?) ?? '';
    final String param = args.option('param') ?? '';
    // WHY: ArgResults typed accessor instead of a raw `args['k'] as T` cast (require_null_safe_json_access).
    final List<String> imports = <String>[...(args.multiOption('import'))];
    String id = 'snippet';

    if (ruleId != null) {
      final List<CatalogEntry> hits = c.catalog
          .where(
            (CatalogEntry e) =>
                e.id == ruleId && e.isMatchable && e.replacement != null,
          )
          .toList();
      if (hits.isEmpty) {
        c.err.writeln(
          'No matchable rule with a replacement named "$ruleId". Try `saropa_scan catalog --list`.',
        );
        return 2;
      }
      final CatalogEntry e = hits.first;
      final RegExp holes = RegExp(r'\$[2-9A-F]');
      if (e.matcher != 'tokens' ||
          holes.hasMatch(e.pattern) ||
          holes.hasMatch(e.replacement!)) {
        c.err.writeln(
          'Rule "$ruleId" has several operands; use snippet mode (--original/--replacement --type) or `saropa_scan catalog --verify`.',
        );
        return 2;
      }
      id = ruleId;
      original = e.pattern.replaceAll(r'$1', param);
      replacement = e.replacement!.replaceAll(r'$1', param);
      if (type.isEmpty) type = e.receiverType;
      if (e.import.isNotEmpty) imports.add(e.import);
    }
    if (original == null || replacement == null) {
      c.err.writeln('Give --rule <id>, or both --original and --replacement.');
      return 2;
    }
    if (type.isEmpty) type = 'String?';

    final List<String> samples = args.multiOption('sample');
    final EquivalenceCase ec = EquivalenceCase(
      id: id,
      original: original,
      replacement: replacement,
      param: param,
      type: type,
      samples: samples.isEmpty ? null : samples,
      imports: imports,
    );
    if (ec.effectiveSamples.isEmpty) {
      c.err.writeln(
        'No built-in samples for type "$type"; pass --sample <dart literal> (repeatable).',
      );
      return 2;
    }
    final String? pkgRoot = (args['package-root'] as String?) ??
        findUtilsPackageRoot(Directory.current.path);
    final int secs = int.tryParse(args.option('timeout') ?? '') ?? 60;
    c.err.writeln(
      'warning: running a generated harness (scrubbed environment, killed after ${secs}s; no network or filesystem isolation).',
    );

    final EquivalenceResult res;
    try {
      res = await runEquivalence(
        ec,
        allowExec: true,
        timeout: Duration(seconds: secs),
        packageRoot: imports.any((String i) => i.startsWith('package:'))
            ? pkgRoot
            : null,
      );
    } on ArgumentError catch (e) {
      c.err.writeln('Refusing to build the harness: ${e.message}');
      return 2;
    }
    // 0 = proven equivalent on the samples, 1 = diverges, 2 = could not be run.
    final int code = !res.ran ? 2 : (res.equivalent ? 0 : 1);
    if (json) {
      c.out.writeln(
        prettyJson.convert(<String, dynamic>{
          'version': 1,
          'id': id,
          'ran': res.ran,
          'equivalent': res.equivalent,
          'samples': res.samples,
          'mismatches': res.mismatches,
          if (res.error != null) 'error': res.error,
          'exitCode': code,
        }),
      );
      return code;
    }
    if (!res.ran) {
      c.out.writeln(
        'UNPROVEN: the harness did not run: ${(res.error ?? '').trim().split('\n').take(6).join('\n')}',
      );
    } else if (res.equivalent) {
      c.out.writeln(
        'EQUIVALENT: "$id" matched on all ${res.samples} sample input(s).',
      );
    } else {
      c.out.writeln(
        'DIVERGES: "$id" differs on ${res.mismatches.length} of ${res.samples} sample input(s):',
      );
      for (final Map<String, dynamic> m in res.mismatches.take(10)) {
        c.out.writeln(
          '  input ${jsonEncode(m['input'])}: original ${m['original']}, replacement ${m['replacement']}',
        );
      }
    }
    return code;
  }
}
