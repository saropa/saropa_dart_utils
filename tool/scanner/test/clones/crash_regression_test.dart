import 'package:saropa_scan/src/clones/anti_unifier.dart';
import 'package:saropa_scan/src/clones/clone_detector.dart';
import 'package:saropa_scan/src/clones/clone_models.dart';
import 'package:saropa_scan/src/clones/block_extractor.dart';
import 'package:saropa_scan/src/clones/similarity/options.dart';
import 'package:test/test.dart';

/// Error-recovered ASTs (here: the unsupported primary-constructor syntax of
/// deckerst/aves and rustdesk) start the whole-function block AFTER the name
/// token. The anti-unifier then built a negative replace range and the whole
/// `dupes` run died with `RangeError (start): ... -19`.
String _cls(String n) =>
    '''
class $n({
  required super.a,
  required super.b,
}) extends Base {
  this : super(nsUri: Ns.x$n);

  @override
  List<(String, String)> get dataProps => [
    ('\${nsPrefix}Data', '\${nsPrefix}Mime'),
    ('\${nsPrefix}Alpha', '\${nsPrefix}Beta'),
  ];

  void run(int x) {
    final y = x + 1;
    if (y > 3) {
      print(y);
    }
    final z = y * 2;
    print(z);
    helper(y, z);
    helper(z, y);
  }
}
''';

void main() {
  test('function blocks never carry a name span outside their own span', () {
    final u = extractFile('a.dart', _cls('A'), minStatements: 1)!;
    for (final b in u.blocks.where((b) => b.kind == BlockKind.function)) {
      if (b.nameOffset >= 0) {
        expect(b.nameOffset, greaterThanOrEqualTo(b.offset));
        expect(b.nameEnd, lessThanOrEqualTo(b.end));
      }
      expect(b.bodyOffset, greaterThanOrEqualTo(b.offset));
    }
  });

  test('detecting + suggesting on recovered ASTs does not throw', () {
    final units = <String, FileUnit>{
      for (final n in ['A', 'B', 'C'])
        '${n.toLowerCase()}.dart': extractFile(
          '${n.toLowerCase()}.dart',
          _cls(n),
          minStatements: 1,
        )!,
    };
    final det = CloneDetector(
      options: CloneOptions.defaults().copyWith(minStatements: 1),
    );
    final clusters = det.detect(units);
    for (final c in clusters) {
      expect(() => suggestUtil(c, units), returnsNormally);
    }
  });

  test('suggestUtil swallows a malformed block instead of throwing', () {
    final u = extractFile('a.dart', _cls('A'), minStatements: 1)!;
    final good = u.blocks.firstWhere((b) => b.kind == BlockKind.function);
    final bad = CloneBlock(
      file: 'a.dart',
      kind: BlockKind.function,
      tokStart: good.tokStart,
      tokEnd: good.tokEnd,
      offset: good.offset + 50,
      end: good.end,
      range: good.range,
      statementCount: 1,
      blockId: -1,
      windowStart: -1,
      nameOffset: good.offset,
      nameEnd: good.offset + 3,
      bodyOffset: good.offset,
    );
    final c = CloneCluster(
      id: 'x',
      blocks: [bad, bad, bad],
      nearMiss: false,
      similarity: 1,
    );
    expect(() => suggestUtil(c, {'a.dart': u}), returnsNormally);
  });
}
