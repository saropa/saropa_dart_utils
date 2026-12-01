// Feature 7: intent search. TF-IDF index over CAPABILITIES.md so users can
// find a util from natural language ("trim and null if empty").
// CLI: saropa_scan find "<query>" [--top 5]
import 'dart:math' as math;

/// One catalog entry.
class CatalogDoc {
  CatalogDoc(this.symbol, this.kind, this.description, this.path);
  final String symbol;
  final String kind;
  final String description;

  /// e.g. `string/string_extensions.dart`
  final String path;
  String get importLine => "import 'package:saropa_dart_utils/$path';";
}

/// Search hit.
class SearchHit {
  SearchHit(this.doc, this.score);
  final CatalogDoc doc;
  final double score;
}

final RegExp _fileHead = RegExp(r'^### `([^`]+)`');
final RegExp _row = RegExp(r'^\| `([^`]+)`(?: on `[^`]*`)? \| (\w[\w ]*) \| (.*) \|$');

/// Parses CAPABILITIES.md text into docs (skips class/constructor noise rows
/// without description and `toString`).
List<CatalogDoc> parseCapabilities(String md) {
  final List<CatalogDoc> out = <CatalogDoc>[];
  String path = '';
  for (final String line in md.split('\n')) {
    final RegExpMatch? h = _fileHead.firstMatch(line);
    if (h != null) {
      path = h.group(1)!;
      continue;
    }
    final RegExpMatch? r = _row.firstMatch(line);
    if (r == null || path.isEmpty) continue;
    final String sym = r.group(1)!.split(' ').first;
    if (sym == 'toString' || sym == 'hashCode' || sym == '==') continue;
    out.add(CatalogDoc(sym, r.group(2)!.trim(), r.group(3)!.trim(), path));
  }
  return out;
}

const Set<String> _stop = <String>{
  'a', 'an', 'the', 'of', 'to', 'in', 'is', 'it', 'if', 'or', 'and', 'for', 'on', 'with', 'by', 'as', 'at', 'this', 'that', 'be', 'from', 'are', 'returns', 'return', 'string', 'value',
};

const Map<String, String> _synonyms = <String, String>{
  'blank': 'empty',
  'nothing': 'empty',
  'nil': 'null',
  'cut': 'truncate',
  'shorten': 'truncate',
  'strip': 'trim',
  'uppercase': 'capitalize',
  'dedupe': 'unique',
  'distinct': 'unique',
};

/// Extra concept a token implies (e.g. trimming deals with whitespace).
const Map<String, String> _expansions = <String, String>{'trim': 'whitespace'};

String _stem(String w) {
  String r = w;
  for (final String suf in <String>['ing', 'ed', 'es', 's']) {
    if (w.length > suf.length + 3 && w.endsWith(suf)) {
      r = w.substring(0, w.length - suf.length);
      break;
    }
  }
  // Unify `duplicate` / `duplicates` / `duplicated`.
  return r.length > 4 && r.endsWith('e') ? r.substring(0, r.length - 1) : r;
}

/// Splits text into lowercase, camelCase-aware, stemmed, stop-filtered tokens.
List<String> tokenize(String text) {
  final String spaced = text.replaceAllMapped(RegExp(r'([a-z0-9])([A-Z])'), (Match m) => '${m[1]} ${m[2]}');
  final List<String> out = <String>[];
  for (final String raw in spaced.toLowerCase().split(RegExp(r'[^a-z0-9]+'))) {
    if (raw.isEmpty || _stop.contains(raw)) continue;
    final String t = _stem(_synonyms[raw] ?? raw);
    if (_stop.contains(t)) continue;
    out.add(t);
    final String? extra = _expansions[t];
    if (extra != null) out.add(extra);
  }
  return out;
}

/// TF-IDF index with cosine scoring. Symbol-name tokens are weighted x3.
class IntentIndex {
  IntentIndex(this.docs) {
    for (final CatalogDoc d in docs) {
      final Map<String, double> tf = <String, double>{};
      void add(Iterable<String> toks, double w) {
        for (final String t in toks) {
          tf.update(t, (double v) => v + w, ifAbsent: () => w);
        }
      }

      add(tokenize(d.symbol), 3);
      add(tokenize(d.description), 1);
      add(tokenize(d.path), 0.5);
      _tf.add(tf);
      for (final String t in tf.keys) {
        _df.update(t, (int v) => v + 1, ifAbsent: () => 1);
      }
    }
    for (final Map<String, double> tf in _tf) {
      double n = 0;
      tf.forEach((String t, double c) {
        final double w = c * _idf(t);
        n += w * w;
      });
      _norm.add(math.sqrt(n));
    }
  }
  final List<CatalogDoc> docs;
  final List<Map<String, double>> _tf = <Map<String, double>>[];
  final List<double> _norm = <double>[];
  final Map<String, int> _df = <String, int>{};

  double _idf(String t) => math.log((docs.length + 1) / ((_df[t] ?? 0) + 1)) + 1;

  /// Top [k] hits for [query].
  List<SearchHit> search(String query, {int k = 5}) {
    final Map<String, double> q = <String, double>{};
    for (final String t in tokenize(query)) {
      q.update(t, (double v) => v + 1, ifAbsent: () => 1);
    }
    if (q.isEmpty) return <SearchHit>[];
    double qn = 0;
    q.forEach((String t, double c) {
      final double w = c * _idf(t);
      qn += w * w;
    });
    qn = math.sqrt(qn);
    final List<SearchHit> hits = <SearchHit>[];
    for (int i = 0; i < docs.length; i++) {
      double dot = 0, covered = 0, all = 0;
      q.forEach((String t, double c) {
        final double? d = _tf[i][t];
        all += c * _idf(t);
        if (d != null) {
          dot += c * _idf(t) * d * _idf(t);
          covered += c * _idf(t);
        }
      });
      // Cosine, scaled by how much of the query's idf mass the doc covers, so
      // docs matching every concept beat docs matching one concept strongly.
      if (dot > 0 && _norm[i] > 0) {
        final double coverage = all == 0 ? 0 : covered / all;
        hits.add(SearchHit(docs[i], dot / (qn * _norm[i]) * coverage * coverage));
      }
    }
    hits.sort((SearchHit a, SearchHit b) => b.score.compareTo(a.score));
    return hits.take(k).toList();
  }
}
