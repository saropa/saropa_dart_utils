import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:saropa_scan/saropa_scan.dart';
import 'package:saropa_scan/src/verify/apply_verification.dart';
import 'package:saropa_scan/src/wow/sarif_ci.dart';
import 'package:test/test.dart';

/// Builds a one-document catalog JSON text from raw [entries].
String _doc(List<Map<String, dynamic>> entries) =>
    jsonEncode(<String, dynamic>{'version': 1, 'entries': entries});

/// A matchable token rule for `$1.isEmpty ? null : $1` (any id/why).
Map<String, dynamic> _rule(String id, {String? why, String pattern = ''}) =>
    <String, dynamic>{
      'id': id,
      'util': 'StringExtensions.nullIfEmpty',
      'import': 'package:saropa_dart_utils/string/string_extensions.dart',
      'pattern': pattern.isEmpty ? r'$1.isEmpty ? null : $1' : pattern,
      'replacement': r'$1.nullIfEmpty()',
      'matcher': 'tokens',
      'confidence': 0.9,
      'safety': 'review',
      'message': 'Consider string.nullIfEmpty().',
      if (why != null) 'why': why,
    };

const String _why = 'One call states the intent and cannot swap the branches.';

void main() {
  group('why inheritance', () {
    test('should copy the one why to every entry of the id across files', () {
      final entries = loadCatalogTexts(<String>[
        _doc(<Map<String, dynamic>>[_rule('s.n', why: _why)]),
        _doc(<Map<String, dynamic>>[
          _rule('s.n', pattern: r'$1.isNotEmpty ? $1 : null'),
        ]),
      ]);
      expect(entries, hasLength(2));
      expect(entries.map((e) => e.why), everyElement(_why));
    });

    test('should not give a reason to entries of a different id', () {
      final entries = loadCatalogTexts(<String>[
        _doc(<Map<String, dynamic>>[
          _rule('s.n', why: _why),
          _rule('s.other', pattern: r'$1.isNotEmpty ? $1 : null'),
        ]),
      ]);
      final other = entries.singleWhere((e) => e.id == 's.other');
      expect(other.why, isEmpty);
    });

    test('should keep an explicit why and trim whitespace', () {
      final entries = inheritWhy(<CatalogEntry>[
        CatalogEntry.fromJson(_rule('s.n', why: '  $_why \n')),
        CatalogEntry.fromJson(
          _rule('s.n', why: 'Other.', pattern: r'$1.isNotEmpty ? $1 : null'),
        ),
      ]);
      expect(entries.first.why, _why);
      expect(entries.last.why, 'Other.');
    });

    test('should round-trip why through toJson (worker isolates)', () {
      final e = CatalogEntry.fromJson(_rule('s.n', why: _why));
      expect(CatalogEntry.fromJson(e.toJson()).why, _why);
      // No key at all when empty, so old catalog hashes stay stable.
      expect(
          CatalogEntry.fromJson(_rule('s.n')).toJson(), isNot(contains('why')));
    });

    test('should survive verification downgrades', () {
      final e = CatalogEntry.fromJson(
        _rule('s.n', why: _why)..['safety'] = 'safe',
      );
      final applied = applyVerification(<CatalogEntry>[
        e
      ], <String, dynamic>{
        'rules': <String, dynamic>{
          's.n': <String, dynamic>{
            'patterns': <Map<String, dynamic>>[
              <String, dynamic>{
                'pattern': e.pattern,
                'status': 'diverged',
              },
            ],
          },
        },
      });
      expect(applied.single.why, _why);
    });

    test('should keep an existing why when catalog --refresh rewrites', () {
      final dir = Directory.systemTemp.createTempSync('why_refresh_');
      addTearDown(() => dir.deleteSync(recursive: true));
      const ref = CatalogEntry(
        id: 'string.x',
        util: 'X.x',
        import: 'package:saropa_dart_utils/string/x.dart',
      );
      writeGenerated(dir, <CatalogEntry>[ref.withWhy(_why)]);
      // A fresh generation knows nothing of reasons.
      writeGenerated(dir, <CatalogEntry>[ref]);
      final again = loadCatalog(dir);
      expect(again.single.why, _why);
      expect(File(p.join(dir.path, 'generated.json')).existsSync(), isTrue);
    });
  });

  group('message composition', () {
    test('should read "<headline> Why: <why> Replace with `x`."', () {
      final m = CatalogMatcher(
        loadCatalogTexts(<String>[
          _doc(<Map<String, dynamic>>[_rule('s.n', why: _why)]),
        ]),
      );
      final f = m.scanSource('var a = s.isEmpty ? null : s;\n', 'lib/a.dart');
      expect(
        f.single.message,
        'Consider string.nullIfEmpty(). Why: $_why Replace with `s.nullIfEmpty()`.',
      );
      expect(f.single.why, _why);
      expect(f.single.toJson()['why'], _why);
      expect(Finding.fromJson(f.single.toJson()).why, _why);
    });

    test('should leave the message unchanged when the rule has no why', () {
      final m = CatalogMatcher(
        loadCatalogTexts(<String>[
          _doc(<Map<String, dynamic>>[_rule('s.n')]),
        ]),
      );
      final f = m.scanSource('var a = s.isEmpty ? null : s;\n', 'lib/a.dart');
      expect(
        f.single.message,
        'Consider string.nullIfEmpty(). Replace with `s.nullIfEmpty()`.',
      );
      expect(f.single.toJson(), isNot(contains('why')));
    });

    test('should add a period after a headline that lacks one', () {
      expect(composeWhyMessage('Consider x', _why), 'Consider x. Why: $_why');
      expect(composeWhyMessage('Consider x.', _why), 'Consider x. Why: $_why');
      expect(composeWhyMessage('', _why), 'Why: $_why');
      expect(composeWhyMessage('Consider x.', ''), 'Consider x.');
    });

    test('should strip only the reason for corroboration searches', () {
      final msg = composeWhyMessage('Consider a.', 'Unlike b, it is safe.');
      expect(messageWithoutWhy(msg, 'Unlike b, it is safe.'), 'Consider a. ');
      expect(messageWithoutWhy(msg, ''), msg);
    });
  });

  group('other surfaces', () {
    test('should not corroborate on a util named only in the why', () {
      final range = <String, dynamic>{
        'startLine': 1,
        'startCol': 1,
        'endLine': 1,
        'endCol': 9,
      };
      const why = 'Unlike initials, it keeps the case.';
      final cat = <Map<String, dynamic>>[
        <String, dynamic>{
          'ruleId': 'string.other',
          'file': 'lib/p.dart',
          'range': range,
          'message': composeWhyMessage('Consider s.other().', why),
          'why': why,
          'confidence': 0.9,
        },
      ];
      final lib = <Map<String, dynamic>>[
        <String, dynamic>{
          'ruleId': 'lib.string.initials',
          'file': 'lib/p.dart',
          'range': range,
          'libmatch': <String, dynamic>{'util': 'StringExtensions.initials'},
        },
      ];
      final m = mergeWithCatalog(cat, lib);
      expect(m.suppressed, 1);
      expect(m.corroborated, 0);
    });

    test('should give every library-copy tier a sentence reason', () {
      for (final t in MatchTier.values) {
        expect(libMatchWhy(t), endsWith('.'));
      }
    });

    test('should put the why in SARIF rule fullDescription and help', () {
      const f = Finding(
        kind: 'replaceable',
        ruleId: 's.n',
        file: 'lib/a.dart',
        range: Range(startLine: 1, startCol: 1, endLine: 1, endCol: 2),
        severity: 'info',
        message: 'm',
        why: _why,
      );
      final sarif = jsonDecode(renderSarif(<Finding>[f])) as Map;
      final rule = (((sarif['runs'] as List).single as Map)['tool']
          as Map)['driver']['rules'][0] as Map;
      expect((rule['fullDescription'] as Map)['text'], _why);
      expect((rule['help'] as Map)['text'], _why);
      final ci = toSarif(<Map<String, dynamic>>[f.toJson()]);
      final ciRule = (((ci['runs'] as List).single as Map)['tool']
          as Map)['driver']['rules'][0] as Map;
      expect((ciRule['fullDescription'] as Map)['text'], _why);
    });
  });
}
