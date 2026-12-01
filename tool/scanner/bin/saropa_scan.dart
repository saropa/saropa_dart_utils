import 'dart:io';

import 'package:saropa_scan/src/cli.dart';

Future<void> main(List<String> args) async {
  final code = await runCliMain(args);
  exit(code);
}
