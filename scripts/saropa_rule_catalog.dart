/// Prints the installed saropa_lints rule names and ignore aliases as JSON,
/// for check_stale_ignores.py.
library;

import 'dart:convert';
import 'dart:io';

import 'package:saropa_lints/saropa_lints.dart' show allSaropaRules;
// The package's own alias rules, reused so the check honors exactly the ids the
// scanner honors.
import 'package:saropa_lints/src/scan/ignore_id_audit.dart' show buildIgnoreAliasMap;

void main() {
  final rules = allSaropaRules;
  stdout.write(
    jsonEncode(<String, Object>{
      'rules': [for (final rule in rules) rule.code.lowerCaseName],
      'aliases': buildIgnoreAliasMap(rules),
    }),
  );
}
