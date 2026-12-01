/// Subcommands registered by the "provenance" wiring group: `comments`,
/// `verify-provenance` and `revert`. Each lives in its own file under
/// lib/src/commands/.
library;

import '../runner_api.dart';
import 'provenance_comments.dart';
import 'provenance_revert.dart';
import 'provenance_verify.dart';

Map<String, SubcommandRunner> provenanceCommands() =>
    <String, SubcommandRunner>{
      'comments': commentsCommand(),
      'verify-provenance': verifyProvenanceCommand(),
      'revert': revertCommand(),
    };
