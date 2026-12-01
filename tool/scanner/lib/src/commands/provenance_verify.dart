/// `saropa_scan verify-provenance [--rev ref] [--strict] [--json]`.
library;

import 'provenance_command.dart';

ProvenanceCommand verifyProvenanceCommand() => ProvenanceCommand(
      'verify-provenance',
      'Check that commits made by "fix --commit-per" still match what the tool recorded',
      flags: <String>['strict', 'json'],
      options: <String>['rev', 'root', 'max-commits'],
    );
