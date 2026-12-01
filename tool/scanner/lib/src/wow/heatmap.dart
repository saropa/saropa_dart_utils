// Feature 10: heatmap HTML report - treemap by folder, area = LOC,
// colour = share of LOC that is replaceable (red).
// CLI: scan --format heatmap > heatmap.html
import 'common.dart';

class _Node {
  _Node(this.name);
  final String name;
  final Map<String, _Node> kids = <String, _Node>{};
  int loc = 0;
  int replaceable = 0;
  bool get isFile => kids.isEmpty;
}

String _esc(String s) => s
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;');

/// Builds the folder tree. [fileLoc] maps file -> total LOC; replaceable LOC
/// is the union of lines covered by `replaceable` findings (capped at total).
_Node _build(Map<String, int> fileLoc, List<Finding> findings) {
  final Map<String, Set<int>> lines = <String, Set<int>>{};
  for (final Finding f in findings) {
    if (!isReplaceable(f)) continue;
    final Set<int> s = lines.putIfAbsent(findingFile(f), () => <int>{});
    for (int l = findingStartLine(f); l <= findingEndLine(f); l++) {
      s.add(l);
    }
  }
  final _Node root = _Node('.');
  fileLoc.forEach((String file, int loc) {
    _Node n = root;
    final List<String> parts = file.replaceAll(r'\', '/').split('/');
    final int rep = (lines[file.replaceAll(r'\', '/')]?.length ?? 0).clamp(
      0,
      loc,
    );
    root
      ..loc += loc
      ..replaceable += rep;
    for (final String p in parts) {
      n = n.kids.putIfAbsent(p, () => _Node(p));
      n
        ..loc += loc
        ..replaceable += rep;
    }
  });
  return root;
}

String _color(double ratio) {
  // green (120) -> red (0), saturating early so small ratios still show.
  final double t = (ratio * 4).clamp(0, 1).toDouble();
  final int hue = (120 * (1 - t)).round();
  return 'hsl($hue,65%,${ratio == 0 ? 38 : 45}%)';
}

void _render(
  _Node n,
  StringBuffer b,
  double x,
  double y,
  double w,
  double h,
  bool horizontal,
  int depth,
) {
  final double ratio = n.loc == 0 ? 0 : n.replaceable / n.loc;
  final String title =
      '${n.name}: ${n.loc} LOC, ${n.replaceable} replaceable (${(ratio * 100).toStringAsFixed(1)}%)';
  b.write(
    '<div class="n${n.isFile ? ' f' : ''}" style="left:${x.toStringAsFixed(3)}%;top:${y.toStringAsFixed(3)}%;'
    'width:${w.toStringAsFixed(3)}%;height:${h.toStringAsFixed(3)}%;background:${n.isFile ? _color(ratio) : 'transparent'}" '
    'title="${_esc(title)}">',
  );
  if (n.isFile) {
    if (w > 6 && h > 4) b.write('<span>${_esc(n.name)}</span>');
  } else {
    b.write('<b>${_esc(n.name)}</b>');
    final List<_Node> kids = n.kids.values.toList()
      ..sort((_Node a, _Node c) => c.loc.compareTo(a.loc));
    // Slice-and-dice layout inside a 3% header gutter, alternating direction.
    final double top = depth == 0 ? 0 : 4;
    double off = 0;
    final double total = n.loc == 0 ? 1 : n.loc.toDouble();
    for (final _Node k in kids) {
      final double frac = k.loc / total;
      if (horizontal) {
        _render(k, b, off, top, frac * 100, 100 - top, !horizontal, depth + 1);
      } else {
        _render(
          k,
          b,
          0,
          top + off * (100 - top) / 100,
          100,
          frac * (100 - top),
          !horizontal,
          depth + 1,
        );
      }
      off += frac * 100;
    }
  }
  b.write('</div>');
}

/// Self-contained HTML heatmap.
String renderHeatmapHtml(
  Map<String, int> fileLoc,
  List<Finding> findings, {
  String title = 'saropa_scan heatmap',
}) {
  final _Node root = _build(fileLoc, findings);
  final StringBuffer body = StringBuffer();
  _render(root, body, 0, 0, 100, 100, true, 0);
  final double pct = root.loc == 0 ? 0 : root.replaceable * 100 / root.loc;
  return '''<!doctype html>
<html lang="en"><head><meta charset="utf-8"><title>${_esc(title)}</title>
<style>
body{font:14px system-ui,sans-serif;margin:16px;background:#fff;color:#111}
@media(prefers-color-scheme:dark){body{background:#161616;color:#eee}}
#map{position:relative;width:100%;height:70vh;border:1px solid #888}
.n{position:absolute;box-sizing:border-box;border:1px solid rgba(0,0,0,.35);overflow:hidden}
.n>b{position:absolute;top:0;left:2px;font-size:11px;opacity:.8}
.f span{font-size:10px;color:#fff;padding:1px 2px;display:block;white-space:nowrap}
</style></head><body>
<h1>${_esc(title)}</h1>
<p>${root.loc} LOC, ${root.replaceable} replaceable (${pct.toStringAsFixed(1)}%). Area = LOC; red = more replaceable.</p>
<div id="map">$body</div></body></html>
''';
}
