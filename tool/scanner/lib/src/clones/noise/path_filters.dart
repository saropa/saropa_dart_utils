/// Paths that are test, example, fixture, docs or translation material.
///
/// Mirrors `defaultLowPriority` of the scanner config (test/example/benchmark/
/// tool) and adds the data directories the dogfood run showed to dominate
/// clusters (`test_data`, `website/i18n`, screenshots).
library;

const Set<String> _anySegment = <String>{
  'test',
  'tests',
  'integration_test',
  'test_driver',
  'test_data',
  'testdata',
  'test_fixtures',
  'fixtures',
  'example',
  'examples',
  'benchmark',
  'benchmarks',
  'i18n',
  'screenshots',
};

const Set<String> _topSegment = <String>{
  'tool',
  'tools',
  'website',
  'docs',
  'doc',
};

/// True when [path] (relative, any separator) is low-priority material.
bool isLowPriorityPath(String path) {
  final p = path.replaceAll(r'\', '/');
  if (p.endsWith('_test.dart')) return true;
  final segs = p.split('/');
  // Inside `lib/` or `src/` a folder called `test` or `example` is a feature
  // of the package (e.g. lint fixes for test code), not test code itself.
  var production = false;
  for (var i = 0; i < segs.length - 1; i++) {
    final s = segs[i];
    if (s == 'lib' || s == 'src') production = true;
    if (!production && _anySegment.contains(s)) return true;
    if (i == 0 && _topSegment.contains(s)) return true;
  }
  return false;
}
