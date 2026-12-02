@Tags(['slow', 'git'])
library;

import 'dart:io';

import 'package:saropa_scan/src/commands/group_provenance.dart';
import 'package:saropa_scan/src/provenance/provenance.dart';
import 'package:test/test.dart';

import 'util.dart';

void main() {
  test('provenanceCommands registers the three subcommands', () {
    expect(provenanceCommands().keys, <String>{
      'comments',
      'verify-provenance',
      'revert',
    });
    for (final c in provenanceCommands().values) {
      expect(c.description, isNot(contains('WS-')));
    }
  });

  test('--limit spans commit-per steps; applied lists the findings', () async {
    final Directory d = makeRepo(<String, String>{
      'lib/a.dart':
          "String a(String? x) {\n  return x ?? '';\n}\nString b(String? x) {\n  return x ?? '';\n}\n",
      'lib/b.dart': "String c(String? x) {\n  return x ?? '';\n}\n",
    });
    addTearDown(() => d.deleteSync(recursive: true));
    final List<Map<String, dynamic>> fs = <Map<String, dynamic>>[
      ...scanDir(d, 'rule.one', "x ?? ''", 'x.orEmpty'),
    ];
    final ProvenanceFixReport rep = await runFixWithProvenance(
      root: d.path,
      findings: fs,
      config: gitCfg(),
      tool: kTool,
      limit: 2,
    );
    expect(rep.applied, 2);
    expect(rep.steps.single.fix.applied.length, 2);
    expect(
      File('${d.path}/lib/b.dart').readAsStringSync(),
      contains("x ?? ''"),
    );
  });
}
