// Low-priority code (test/**). The same idioms are planted here.
import '../lib/models/user.dart';

void main() {
  final users = <User>[];
  // DEMO: expect iterable.countWhere
  final withMail = users.where((u) => u.email != null).length;
  // DEMO: expect string.containsIgnoreCase
  final hit = 'Hello'.toLowerCase().contains('he'.toLowerCase());
  // DEMO: expect datetime.addDays
  final tomorrow = DateTime.now().add(Duration(days: 1));
  print('$withMail $hit $tomorrow');
}
