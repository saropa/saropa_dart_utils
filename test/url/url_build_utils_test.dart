import 'package:flutter_test/flutter_test.dart';
import 'package:saropa_dart_utils/url/url_build_utils.dart';

void main() {
  // Fragments must be removed entirely: no trailing '#' in toString().
  group('buildUri', () {
    test('returns base unchanged when no path or query', () {
      final Uri uri = buildUri('https://example.com/a');
      expect(uri.toString(), 'https://example.com/a');
      expect(uri.fragment, '');
    });

    test('resolves a path against the base', () {
      expect(
        buildUri('https://example.com/base/', path: 'sub/page').toString(),
        'https://example.com/base/sub/page',
      );
    });

    test('appends a query string', () {
      final Uri uri = buildUri('https://example.com/a', query: <String, String>{'q': 'hello'});
      expect(uri.queryParameters, <String, String>{'q': 'hello'});
    });

    test('component-encodes query values with spaces', () {
      final Uri uri = buildUri('https://example.com/a', query: <String, String>{'q': 'a b'});
      expect(uri.query, 'q=a%20b');
      expect(uri.queryParameters['q'], 'a b');
    });

    test('strips fragment content from the base', () {
      final Uri uri = buildUri('https://example.com/a#top');
      expect(uri.fragment, '');
      expect(uri.toString(), 'https://example.com/a');
    });

    test('accepts an http scheme', () {
      expect(buildUri('http://example.com').toString(), 'http://example.com');
    });

    test('accepts scheme case-insensitively', () {
      expect(buildUri('HTTPS://example.com/a').toString(), 'https://example.com/a');
    });

    test('empty query map produces no query string', () {
      expect(buildUri('https://example.com/a', query: <String, String>{}).query, '');
    });

    test('throws FormatException for a base without a scheme', () {
      expect(() => buildUri('example.com/a'), throwsFormatException);
    });

    test('throws FormatException for a non-http(s) scheme (SSRF safety)', () {
      expect(() => buildUri('ftp://example.com/file'), throwsFormatException);
    });

    test('throws FormatException for a file scheme', () {
      expect(() => buildUri('file:///etc/passwd'), throwsFormatException);
    });
  });

  group('stripFragment', () {
    test('removes the fragment and its delimiter', () {
      final Uri uri = stripFragment(Uri.parse('https://x.com/a#top'));
      expect(uri.fragment, '');
      expect(uri.toString(), 'https://x.com/a');
    });

    test('a fragment-free uri is unchanged', () {
      final Uri uri = stripFragment(Uri.parse('https://x.com/a'));
      expect(uri.fragment, '');
      expect(uri.toString(), 'https://x.com/a');
    });
  });

  // BUG-038 regression: the query must survive while the fragment disappears.
  group('stripFragment delimiters', () {
    test('keeps the query and drops the #', () {
      expect(stripFragment(Uri.parse('https://x.com/a?q=1#top')).toString(), 'https://x.com/a?q=1');
    });

    test('buildUri with a query has no trailing #', () {
      expect(
        buildUri('https://x.com/a#top', query: <String, String>{'q': '1'}).toString(),
        'https://x.com/a?q=1',
      );
    });
  });
}
