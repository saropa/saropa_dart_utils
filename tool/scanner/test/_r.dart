import 'package:saropa_scan/src/resolve/type_verifier.dart';

Future<void> main() async {
  final v = TypeVerifier(
    '/tmp/claude-0/-home-user-saropa-dart-utils/14bed94a-6c3c-51de-8f07-b9a85b4a63ba/scratchpad/t1',
  );
  print(
    await v.expressionMatches(
      '/tmp/claude-0/-home-user-saropa-dart-utils/14bed94a-6c3c-51de-8f07-b9a85b4a63ba/scratchpad/t1/lib/a.dart',
      20,
      1,
      'String',
    ),
  );
  print(
    await v.receiverMatches(
      '/tmp/claude-0/-home-user-saropa-dart-utils/14bed94a-6c3c-51de-8f07-b9a85b4a63ba/scratchpad/t1/lib/a.dart',
      20,
      9,
      'String',
    ),
  );
  print(v.warnings);
  await v.dispose();
}
