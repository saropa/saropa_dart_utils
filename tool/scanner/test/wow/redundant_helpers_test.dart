import 'package:saropa_scan/src/wow/redundant_helpers.dart';
import 'package:test/test.dart';

void main() {
  const String helpers = '''
bool isBlank(String? s) {
  return s == null || s.isEmpty;
}

String cap(String v) => v.isEmpty ? v : v[0].toUpperCase() + v.substring(1);

bool somethingElse(String? s) => s == null || s.length > 3;
''';
  const String user = '''
void f(String? name, String t) {
  if (isBlank(name)) {}
  final c = cap(t);
  final d = cap(t.trim());
  final g = isBlank;
}
''';

  test('flags block and arrow helpers, not unrelated ones', () {
    final List<Map<String, dynamic>> r = findRedundantHelpers(<String, String>{
      'lib/h.dart': helpers,
    });
    expect(r.map((Map<String, dynamic> f) => f['ruleId']), <String>[
      'helper.string.isNullOrEmpty',
      'helper.string.capitalize',
    ]);
    expect(r.first['range']['startLine'], 1);
    expect(r.first['range']['endLine'], 3);
  });

  test('redirects callers; unredirectable uses downgrade to review', () {
    final List<Map<String, dynamic>> r = findRedundantHelpers(<String, String>{
      'lib/h.dart': helpers,
      'lib/u.dart': user,
    });
    final Map<String, dynamic> blank = r.first;
    final List<dynamic> edits = (blank['fix'] as Map)['edits'] as List<dynamic>;
    expect(edits.first['newText'], '');
    expect(
      edits.any((dynamic e) => e['newText'] == 'name.isNullOrEmpty'),
      isTrue,
    );
    // `final g = isBlank;` is a tear-off we cannot redirect.
    expect(blank['unredirectedUses'], 1);
    expect((blank['fix'] as Map)['safety'], 'review');
    final Map<String, dynamic> cap = r[1];
    // cap(t) redirected, cap(t.trim()) not (complex arg).
    expect(cap['unredirectedUses'], 1);
    expect((cap['related'] as List<dynamic>).length, 1);
  });

  test('safe when all callers redirectable', () {
    final List<Map<String, dynamic>> r = findRedundantHelpers(<String, String>{
      'a.dart':
          'bool blank(String? s) => s == null || s.isEmpty;\nvoid f(String? q){ blank(q); }',
    });
    expect((r.single['fix'] as Map)['safety'], 'safe');
    expect((r.single['fix'] as Map)['addImports'], isNotEmpty);
  });

  test('normalizeBody renames params', () {
    expect(
      normalizeBody('{ return a == null || a.isEmpty; }', <String>['a']),
      r'$0==null||$0.isEmpty',
    );
    expect(normalizeBody('x.alpha', <String>['a']), 'x.alpha');
  });
}
