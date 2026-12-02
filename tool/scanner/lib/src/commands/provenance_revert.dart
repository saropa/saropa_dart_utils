/// `saropa_scan revert (--run id | --rule id | --step id)`.
library;

import 'provenance_command.dart';

ProvenanceCommand revertCommand() => ProvenanceCommand(
      'revert',
      'Undo fix commits made with git (git revert, history is kept)',
      flags: <String>['dry-run', 'allow-dirty'],
      options: <String>['run', 'rule', 'step', 'root', 'sign', 'sign-key'],
    );
