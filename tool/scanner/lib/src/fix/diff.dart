/// Minimal unified-diff generator (LCS over the changed middle region).
library;

List<String> _lines(String s) {
  if (s.isEmpty) return <String>[];
  final List<String> out = s.split('\n');
  if (out.last.isEmpty) out.removeLast();
  return out
      .map((String l) => l.endsWith('\r') ? l.substring(0, l.length - 1) : l)
      .toList();
}

/// Returns a unified diff between [a] and [b] for [path], or '' if equal.
String unifiedDiff(String path, String a, String b, {int context = 3}) {
  if (a == b) return '';
  final List<String> x = _lines(a);
  final List<String> y = _lines(b);
  int pre = 0;
  while (pre < x.length && pre < y.length && x[pre] == y[pre]) {
    pre++;
  }
  int suf = 0;
  while (suf < x.length - pre &&
      suf < y.length - pre &&
      x[x.length - 1 - suf] == y[y.length - 1 - suf]) {
    suf++;
  }
  final List<String> mx = x.sublist(pre, x.length - suf);
  final List<String> my = y.sublist(pre, y.length - suf);

  // Edit script over the middle: entries ' ', '-', '+'.
  final List<(String, String)> ops = <(String, String)>[];
  if (mx.length * my.length > 4000000) {
    for (final String l in mx) {
      ops.add(('-', l));
    }
    for (final String l in my) {
      ops.add(('+', l));
    }
  } else {
    final int n = mx.length, m = my.length;
    final List<List<int>> t = List<List<int>>.generate(
      n + 1,
      (_) => List<int>.filled(m + 1, 0),
    );
    for (int i = n - 1; i >= 0; i--) {
      for (int j = m - 1; j >= 0; j--) {
        t[i][j] = mx[i] == my[j]
            ? t[i + 1][j + 1] + 1
            : (t[i + 1][j] >= t[i][j + 1] ? t[i + 1][j] : t[i][j + 1]);
      }
    }
    int i = 0, j = 0;
    while (i < n && j < m) {
      if (mx[i] == my[j]) {
        ops.add((' ', mx[i]));
        i++;
        j++;
      } else if (t[i + 1][j] >= t[i][j + 1]) {
        ops.add(('-', mx[i++]));
      } else {
        ops.add(('+', my[j++]));
      }
    }
    while (i < n) {
      ops.add(('-', mx[i++]));
    }
    while (j < m) {
      ops.add(('+', my[j++]));
    }
  }

  // Full op list with prefix/suffix context.
  final List<(String, String)> all = <(String, String)>[
    for (int k = 0; k < pre; k++) (' ', x[k]),
    ...ops,
    for (int k = x.length - suf; k < x.length; k++) (' ', x[k]),
  ];

  // Group into hunks.
  final StringBuffer sb = StringBuffer()
    ..writeln('--- a/$path')
    ..writeln('+++ b/$path');
  final List<int> changed = <int>[
    for (int k = 0; k < all.length; k++)
      if (all[k].$1 != ' ') k,
  ];
  int idx = 0;
  while (idx < changed.length) {
    int start = (changed[idx] - context).clamp(0, all.length);
    int last = changed[idx];
    int e = idx;
    while (e + 1 < changed.length && changed[e + 1] - last <= 2 * context + 1) {
      e++;
      last = changed[e];
    }
    final int end = (last + context + 1).clamp(0, all.length);
    int oldStart = 1, newStart = 1;
    for (int k = 0; k < start; k++) {
      if (all[k].$1 != '+') oldStart++;
      if (all[k].$1 != '-') newStart++;
    }
    int oldLen = 0, newLen = 0;
    for (int k = start; k < end; k++) {
      if (all[k].$1 != '+') oldLen++;
      if (all[k].$1 != '-') newLen++;
    }
    sb.writeln(
      '@@ -${oldLen == 0 ? oldStart - 1 : oldStart},$oldLen '
      '+${newLen == 0 ? newStart - 1 : newStart},$newLen @@',
    );
    for (int k = start; k < end; k++) {
      sb.writeln('${all[k].$1}${all[k].$2}');
    }
    idx = e + 1;
    start = end;
  }
  return sb.toString();
}
