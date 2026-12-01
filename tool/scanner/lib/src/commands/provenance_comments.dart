/// `saropa_scan comments strip [path] [--dry-run] [--json]`.
library;

import 'provenance_command.dart';

ProvenanceCommand commentsCommand() => ProvenanceCommand(
      'comments',
      'Remove the "saropa_scan:" comments that fix left behind (comments strip [path])',
      flags: <String>['dry-run', 'json'],
      options: <String>['root'],
    );
