/// Refunds report rendering (part of the DEMO duplicate cluster).
library;

/// DEMO: dupe-cluster. The body of this function is repeated, with small
/// differences, in report_orders.dart, report_invoices.dart and
/// report_refunds.dart.
String renderRefunds(List<Map<String, Object?>> rows, String title) {
  final buffer = StringBuffer();
  var count = 0;
  var sum = 0.0;
  buffer.writeln('== $title ==');
  for (final row in rows) {
    final amount = (row['refund'] as num?)?.toDouble() ?? 0.0;
    if (amount < 0.50) {
      continue;
    }
    count++;
    sum += amount;
    buffer.writeln('${row['id']}: ${amount.toStringAsFixed(2)}');
  }
  buffer.writeln('Refunds: $count');
  buffer.writeln('Total: ${sum.toStringAsFixed(2)}');
  return buffer.toString();
}
