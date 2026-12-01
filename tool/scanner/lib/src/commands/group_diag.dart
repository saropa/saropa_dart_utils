/// Subcommands registered by the "diag" wiring group. Each command lives in its
/// own file under lib/src/commands/ and is added to the map below.
library;

import '../runner_api.dart';
import 'diag_doctor.dart';
import 'diag_explain.dart';
import 'diag_explain_cluster.dart';
import 'diag_why_not.dart';

Map<String, SubcommandRunner> diagCommands() => <String, SubcommandRunner>{
      'explain': ExplainCommand(),
      'why-not': WhyNotCommand(),
      'explain-cluster': ExplainClusterCommand(),
      'doctor': DoctorCommand(),
    };
