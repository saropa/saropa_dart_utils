// Low-priority code (example/**).
import '../lib/formatting/text_format.dart';

void main() {
  final names = <String?>['a', null];
  // DEMO: expect string.orEmpty
  final first = names.first ?? '';
  // DEMO: expect iterable.none
  final empty = !names.any((n) => n == 'zzz');
  print('${titleCase(first)} $empty');
}
