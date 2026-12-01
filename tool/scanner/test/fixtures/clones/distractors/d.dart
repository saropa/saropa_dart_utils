int sum(List<int> xs) {
  var total = 0;
  for (final x in xs) {
    total += x;
  }
  return total;
}

String greet(String name) {
  final a = 'Hello';
  final b = name.trim();
  final c = '$a, $b';
  final d = c.toUpperCase();
  final e = d.length;
  return '$d $e';
}
