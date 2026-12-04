import 'package:flutter_test/flutter_test.dart';
import 'package:saropa_dart_utils/enum/enum_iterable_extensions.dart';

enum EnumListTestEnum { value1, value2, value3 }

void main() {
  group('mostOccurrences tests', () {
    test('should return most common element', () {
      final List<EnumListTestEnum> list1 = <EnumListTestEnum>[
        EnumListTestEnum.value1,
        EnumListTestEnum.value2,
        EnumListTestEnum.value2,
        EnumListTestEnum.value3,
        EnumListTestEnum.value3,
        EnumListTestEnum.value3,
      ];
      final MapEntry<Enum, int>? result = list1.mostOccurrences();
      expect(result?.key, EnumListTestEnum.value3);
      expect(result?.value, 3);
    });

    test('should return the element when all are the same', () {
      final List<EnumListTestEnum> list2 = <EnumListTestEnum>[
        EnumListTestEnum.value1,
        EnumListTestEnum.value1,
        EnumListTestEnum.value1,
        EnumListTestEnum.value1,
        EnumListTestEnum.value1,
      ];
      final MapEntry<Enum, int>? result = list2.mostOccurrences();
      expect(result?.key, EnumListTestEnum.value1);
      expect(result?.value, 5);
    });

    test('should return frequency 1 when each element appears once', () {
      final List<EnumListTestEnum> list3 = <EnumListTestEnum>[
        EnumListTestEnum.value1,
        EnumListTestEnum.value2,
        EnumListTestEnum.value3,
      ];
      final MapEntry<Enum, int>? result = list3.mostOccurrences();
      expect(result?.value, 1);
    });

    test('should return null for empty list', () {
      final List<EnumListTestEnum> list4 = <EnumListTestEnum>[];
      expect(list4.mostOccurrences(), isNull);
    });

    test('should return the single element', () {
      final List<EnumListTestEnum> list5 = <EnumListTestEnum>[EnumListTestEnum.value1];
      final MapEntry<Enum, int>? result = list5.mostOccurrences();
      expect(result?.key, EnumListTestEnum.value1);
      expect(result?.value, 1);
    });
  });

  group('byNameTry tests', () {
    test('Test case 1: Case-sensitive match', () {
      const List<EnumListTestEnum> list = EnumListTestEnum.values;
      final EnumListTestEnum? result = list.byNameTry('value1');
      expect(result, EnumListTestEnum.value1);
    });

    test('Test case 2: Case-insensitive match', () {
      const List<EnumListTestEnum> list = EnumListTestEnum.values;
      final EnumListTestEnum? result = list.byNameTry('VALUE2', isCaseSensitive: false);
      expect(result, EnumListTestEnum.value2);
    });

    test('Test case 3: No match found', () {
      const List<EnumListTestEnum> list = EnumListTestEnum.values;
      final EnumListTestEnum? result = list.byNameTry('value4');
      expect(result, isNull);
    });

    test('Test case 4: Null name', () {
      const List<EnumListTestEnum> list = EnumListTestEnum.values;
      final EnumListTestEnum? result = list.byNameTry(null);
      expect(result, isNull);
    });

    test('Test case 5: Empty name', () {
      const List<EnumListTestEnum> list = EnumListTestEnum.values;
      final EnumListTestEnum? result = list.byNameTry('');
      expect(result, isNull);
    });
  });

  group('sortedEnumValues tests', () {
    test('Test case 1: Normal case', () {
      const List<EnumListTestEnum> list = EnumListTestEnum.values;
      final List<EnumListTestEnum> result = list.sortedEnumValues();
      expect(result, <EnumListTestEnum>[
        EnumListTestEnum.value1,
        EnumListTestEnum.value2,
        EnumListTestEnum.value3,
      ]);
    });

    test('Test case 2: Already sorted', () {
      final List<EnumListTestEnum> list = <EnumListTestEnum>[
        EnumListTestEnum.value1,
        EnumListTestEnum.value2,
        EnumListTestEnum.value3,
      ];
      final List<EnumListTestEnum> result = list.sortedEnumValues();
      expect(result, <EnumListTestEnum>[
        EnumListTestEnum.value1,
        EnumListTestEnum.value2,
        EnumListTestEnum.value3,
      ]);
    });

    test('Test case 3: Reverse order', () {
      final List<EnumListTestEnum> list = <EnumListTestEnum>[
        EnumListTestEnum.value3,
        EnumListTestEnum.value2,
        EnumListTestEnum.value1,
      ];
      final List<EnumListTestEnum> result = list.sortedEnumValues();
      expect(result, <EnumListTestEnum>[
        EnumListTestEnum.value1,
        EnumListTestEnum.value2,
        EnumListTestEnum.value3,
      ]);
    });

    test('Test case 4: Single element', () {
      final List<EnumListTestEnum> list = <EnumListTestEnum>[EnumListTestEnum.value2];
      final List<EnumListTestEnum> result = list.sortedEnumValues();
      expect(result, <EnumListTestEnum>[EnumListTestEnum.value2]);
    });

    test('Test case 5: Empty list', () {
      final List<EnumListTestEnum> list = <EnumListTestEnum>[];
      final List<EnumListTestEnum> result = list.sortedEnumValues();
      expect(result, <EnumListTestEnum>[]);
    });
  });

  // BUG-037 sibling: an isEmpty pre-check started an extra iteration.
  group('mostOccurrences over a lazy source', () {
    test('should iterate the source once', () {
      int calls = 0;
      final Iterable<EnumListTestEnum> source = <EnumListTestEnum>[EnumListTestEnum.value1].map((
        EnumListTestEnum v,
      ) {
        calls++;
        return v;
      });
      expect(source.mostOccurrences()?.value, 1);
      expect(calls, 1);
    });
  });
}
