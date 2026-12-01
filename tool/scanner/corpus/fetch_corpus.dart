// Fetches the pinned corpus (corpus.yaml) into a directory OUTSIDE the repo.
// Usage: dart run corpus/fetch_corpus.dart <outDir> [corpus.yaml]
// Sources are only unpacked (tar -xzf), never built or executed.
import 'dart:io';

Future<void> main(List<String> args) async {
  if (args.isEmpty) {
    stderr.writeln('usage: fetch_corpus.dart <outDir> [corpus.yaml]');
    exit(64);
  }
  final out = Directory(args[0])..createSync(recursive: true);
  final yamlPath = args.length > 1
      ? args[1]
      : '${File.fromUri(Platform.script).parent.path}/corpus.yaml';
  final pins = File(yamlPath)
      .readAsLinesSync()
      .map((l) => RegExp(r'^\s*-\s*(\S+)@(\S+)\s*$').firstMatch(l))
      .whereType<RegExpMatch>()
      .map((m) => (m[1]!, m[2]!))
      .toList();
  final client = HttpClient();
  var failed = 0;
  for (final (name, ver) in pins) {
    final dest = Directory('${out.path}/$name-$ver');
    if (File('${dest.path}/pubspec.yaml').existsSync()) continue;
    dest.createSync(recursive: true);
    try {
      final req = await client.getUrl(
        Uri.parse('https://pub.dev/api/archives/$name-$ver.tar.gz'),
      );
      final res = await req.close();
      if (res.statusCode != 200) throw 'HTTP ${res.statusCode}';
      final tgz = File('${dest.path}.tgz');
      await res.pipe(tgz.openWrite());
      final r = await Process.run('tar', ['-xzf', tgz.path, '-C', dest.path]);
      tgz.deleteSync();
      if (r.exitCode != 0) throw r.stderr;
      stdout.writeln('ok   $name@$ver');
    } catch (e) {
      failed++;
      stdout.writeln('FAIL $name@$ver: $e');
    }
  }
  client.close();
  exit(failed == 0 ? 0 : 1);
}
