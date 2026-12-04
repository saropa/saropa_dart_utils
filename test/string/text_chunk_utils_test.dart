import 'package:flutter_test/flutter_test.dart';
import 'package:saropa_dart_utils/string/text_chunk_utils.dart';

void main() {
  // cspell: disable
  group('chunkText', () {
    test('should split into fixed-size chunks when no periods present', () {
      expect(chunkText('abcdefghij', maxChars: 4), <String>['abcd', 'efgh', 'ij']);
    });

    test('should prefer sentence boundaries within the window', () {
      expect(chunkText('One. Two. Three.', maxChars: 8), <String>['One. Two.', 'Three.']);
    });

    test('should return one chunk when text fits in maxChars', () {
      expect(chunkText('short', maxChars: 100), <String>['short']);
    });

    test('should overlap adjacent chunks by the overlap amount', () {
      expect(chunkText('abcdef', maxChars: 3, overlap: 1), <String>['abc', 'cde', 'ef']);
    });

    test('should return the whole text as one chunk when maxChars < 1', () {
      expect(chunkText('whatever', maxChars: 0), <String>['whatever']);
    });

    test('should return empty list for empty text', () {
      expect(chunkText(''), <String>[]);
    });

    test('should drop chunks that trim to empty', () {
      // Trailing spaces after a sentence break produce a chunk that trims away.
      final List<String> chunks = chunkText('Hi.   ', maxChars: 3);
      expect(chunks, <String>['Hi.']);
    });

    test('overlap >= maxChars terminates instead of hanging', () {
      // A rewind larger than the window must not loop forever / overflow the
      // pre-sized buffer; forward progress is forced to at least one char.
      final List<String> chunks = chunkText('abcdefghij', maxChars: 3, overlap: 5);
      expect(chunks, isNotEmpty);
      expect(chunks.length, lessThanOrEqualTo('abcdefghij'.length));
    });
  });

  // BUG-035: sizes and the period search were code units but slices were
  // graphemes, so emoji text was chunked at the wrong place.
  group('BUG-035 chunkText with emoji', () {
    test('should break after the period in emoji text', () {
      expect(chunkText('👋👋. abc', maxChars: 4), <String>['👋👋.', 'abc']);
    });

    test('should count an emoji as one character', () {
      expect(chunkText('👋👋👋👋', maxChars: 2), <String>['👋👋', '👋👋']);
    });
  });
}
