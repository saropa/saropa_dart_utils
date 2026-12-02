/// Subcommands registered by the "ulf" group (Unified Logic Fingerprint prototype).
library;

import '../runner_api.dart';
import 'ulf_command.dart';

Map<String, SubcommandRunner> ulfCommands() => <String, SubcommandRunner>{
      'ulf': UlfCommand(),
    };
