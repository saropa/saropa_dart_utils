/// Subcommands registered by the "libmatch" group (see lib/src/commands/group_*.dart).
library;

import '../runner_api.dart';
import 'libmatch_command.dart';

Map<String, SubcommandRunner> libmatchCommands() => <String, SubcommandRunner>{
      'libmatch': LibMatchCommand(),
    };
