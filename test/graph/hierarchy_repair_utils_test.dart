// Coverage for repairHierarchy and both cycle breaking choices.
import 'package:flutter_test/flutter_test.dart';
import 'package:saropa_dart_utils/graph/hierarchy_utils.dart';

// Compact node notation: 'a' has no parent, 'a>b' has parent b, 'a>' has ''.
List<HierarchyUtils> _nodes(String spec) => <HierarchyUtils>[
  for (final List<String> part in spec.split(' ').map((String token) => token.split('>')))
    HierarchyUtils(part.first, part.length > 1 ? part.last : null),
];

String _show(List<HierarchyUtils> nodes) =>
    nodes.map((HierarchyUtils n) => n.parentId == null ? n.id : '${n.id}>${n.parentId}').join(' ');

// Repairs [nodes] and checks the promise common to every case: the result
// validates and flattens without losing an id.
List<HierarchyUtils> _repair(
  List<HierarchyUtils> nodes, [
  HierarchyCycleBreak cycleBreak = HierarchyCycleBreak.everyMember,
]) {
  final List<HierarchyUtils> repaired = repairHierarchy(nodes, cycleBreak: cycleBreak);
  expect(validateHierarchy(repaired).isValid, isTrue);
  expect(flattenHierarchy(repaired).length, repaired.length);
  return repaired;
}

String _all(String spec) => _show(_repair(_nodes(spec)));

String _one(String spec) => _show(_repair(_nodes(spec), HierarchyCycleBreak.singleLink));

// A subclass whose real parent differs from the one given to the base class, to
// prove that the public getter is what gets read.
class _OverridingNode extends HierarchyUtils {
  const _OverridingNode(String id, this._real) : super(id, 'ignored');
  final String? _real;

  @override
  String? get parentId => _real;
}

// Implements only the public interface, as a caller's own node type may.
class _FakeNode implements HierarchyUtils {
  const _FakeNode(this.id, [this.parentId]);

  @override
  final String id;

  @override
  final String? parentId;
}

// Large inputs: the limit is generous and only catches a stall.
const Timeout _stall = Timeout(Duration(minutes: 2));
const int _size = 100000;

void main() {
  group('repairHierarchy', () {
    test('should return empty for empty input', () => expect(_repair(<HierarchyUtils>[]), isEmpty));
    test('should keep valid input, including unknown parents, in order', () {
      expect(_all('c>r r> o>ghost'), 'c>r r> o>ghost');
    });
    test('should collapse duplicates at their first appearance', () {
      expect(_all('r c>r r> c>r'), 'r c>r');
    });
    test('should keep the first listed parent of a conflicting id', () {
      expect(_all('r s c>s c>r'), 'r s c>s');
    });
    test('should make every cycle member a root and keep descendants linked', () {
      expect(_all('d>c a>b b>a c>b'), 'd>c a b c>b');
    });
    test('should make a self-parent a root and keep its child linked', () {
      expect(_all('x>x y>x'), 'x y>x');
    });
    test('should repair every problem type together', () {
      expect(_all('r a>b b>a x>x x>r k>a k>r r'), 'r a b x k>a');
    });
    test('should leave the input list and its nodes unchanged', () {
      final List<HierarchyUtils> input = _nodes('x>x x>');
      repairHierarchy(input);
      expect(_show(input), 'x>x x>');
    });
    test('should return original objects except where a parent is cut', () {
      const List<HierarchyUtils> nodes = <HierarchyUtils>[
        _OverridingNode('r', ''),
        _OverridingNode('c', 'r'),
        _OverridingNode('x', 'x'),
      ];
      final List<HierarchyUtils> repaired = repairHierarchy(nodes);
      expect(repaired.take(2), <Matcher>[same(nodes[0]), same(nodes[1])]);
      expect(repaired[2], isNot(isA<_OverridingNode>()));
      expect(repaired[2].parentId, isNull);
    });
    test('should honor a subclass that overrides parentId everywhere', () {
      const List<HierarchyUtils> nodes = <HierarchyUtils>[
        _OverridingNode('c', 'r'),
        _OverridingNode('r', null),
        _OverridingNode('x', 'x'),
      ];
      expect(validateHierarchy(nodes).selfParentIds, <String>['x']);
      expect(flattenHierarchy(_repair(nodes)), <(String, int)>[('r', 0), ('c', 1), ('x', 0)]);
    });
    test('should accept a class that only implements the node interface', () {
      const List<HierarchyUtils> nodes = <HierarchyUtils>[_FakeNode('r', ''), _FakeNode('c', 'r')];
      expect(validateHierarchy(nodes).isValid, isTrue);
      expect(flattenHierarchy(nodes), <(String, int)>[('r', 0), ('c', 1)]);
      expect(repairHierarchy(nodes), <Matcher>[same(nodes[0]), same(nodes[1])]);
    });
    test('should repair a very long cycle with a deep tail', timeout: _stall, () {
      final List<HierarchyUtils> repaired = _repair(<HierarchyUtils>[
        for (int i = _size - 1; i > 0; i--) HierarchyUtils('t$i', 't${i - 1}'),
        const HierarchyUtils('t0', 'c0'),
        for (int i = 0; i < _size; i++) HierarchyUtils('c$i', 'c${(i + 1) % _size}'),
      ]);
      expect(repaired.length, _size * 2);
      // Exactly the cycle members were detached.
      expect(repaired.where((HierarchyUtils n) => n.parentId == null).length, _size);
    });
  });

  group('repairHierarchy with singleLink', () {
    test('should cut only the first appearing member of a two-node cycle', () {
      expect(_one('b>a a>b'), 'b a>b');
    });
    test('should keep every other link of a long cycle', () {
      expect(_one('c>b a>d d>c b>a'), 'c a>d d>c b>a');
    });
    test('should cut each of several interleaved cycles once', () {
      expect(_one('p>q x>y q>p y>x'), 'p x q>p y>x');
    });
    test('should choose a cycle member even when a descendant appears first', () {
      expect(_one('d>b a>b b>a'), 'd>b a b>a');
    });
    test('should make a self-parent a root', () => expect(_one('x>x y>x'), 'x y>x'));
    test('should break a cycle formed by first listed parents of conflicting ids', () {
      expect(_one('r a>b b>a a>r b'), 'r a b>a');
    });
    test('should return original objects for every node it does not cut', () {
      final List<HierarchyUtils> nodes = _nodes('a>b b>a');
      final List<HierarchyUtils> repaired = _repair(nodes, HierarchyCycleBreak.singleLink);
      expect(repaired[0], isNot(same(nodes[0])));
      expect(repaired[1], same(nodes[1]));
    });
    test('should still detach every member by default', () {
      expect(_show(repairHierarchy(_nodes('a>b b>a'))), 'a b');
    });
    test('should repair a very large cycle with a single cut', timeout: _stall, () {
      final List<HierarchyUtils> repaired = _repair(<HierarchyUtils>[
        for (int i = 0; i < _size; i++) HierarchyUtils('$i', '${(i + 1) % _size}'),
      ], HierarchyCycleBreak.singleLink);
      expect(repaired.length, _size);
      expect(_show(repaired.where((HierarchyUtils n) => n.parentId == null).toList()), '0');
    });
  });
}
