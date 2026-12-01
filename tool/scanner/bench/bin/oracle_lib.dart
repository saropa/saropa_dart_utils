/// A fake detector for self-testing the harness: reads the ground truth next to the corpus and
/// prints findings as a perfect (or deliberately sloppy) libmatch would.
///
///   dart run bench/bin/score_lib.dart --dir D --detector libmatch \
///       --cmd 'dart run bench/bin/oracle_lib.dart {root}'
///   ... --cmd 'dart run bench/bin/oracle_lib.dart --sloppy {root}'   # all `safe`, decoys flagged
library;

import 'dart:convert';
import 'dart:io';

void main(List<String> argv) {
  final sloppy = argv.contains('--sloppy');
  final root = argv.lastWhere((a) => !a.startsWith('--'));
  final truth = jsonDecode(
    File('$root/../truth.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  final findings = <Map<String, dynamic>>[];
  for (final raw in truth['entries'] as List) {
    final e = (raw as Map).cast<String, dynamic>();
    final decoy = e['kind'] == 'decoy';
    if (decoy && !sloppy) continue;
    final diverge = e['expect'] == 'diverge';
    findings.add({
      'ruleId': 'libmatch',
      'file': e['file'],
      'range': {'startLine': e['startLine'], 'endLine': e['endLine']},
      'member': (e['member'] as Map)['id'],
      'similarity': decoy ? 0.8 : (diverge ? 0.9 : 0.97),
      'diverges': diverge && !sloppy,
      'message': 'oracle',
      'fix': {
        'safety': sloppy || (!diverge && !decoy) ? 'safe' : 'review',
        'edits': [
          {'newText': decoy ? 'x.nothing()' : e['expectedCall']},
        ],
        'addImports': [e['import']],
      },
    });
  }
  stdout.write(jsonEncode({'findings': findings}));
}
