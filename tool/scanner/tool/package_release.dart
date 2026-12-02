// Release helper for saropa_scan (run with `dart run tool/package_release.dart <cmd>` from tool/scanner).
//   check-versions [--exe <path>]   pubspec == scannerVersion const == `--version` == extension scannerVersion
//   checksum <file> <outDir> <ver> <os-arch>   writes saropa_scan-<ver>-<os-arch>[.exe] copy + .sha256
//   manifest <assetsDir> <ver> <repo>          writes saropa_scan-manifest.json from *.sha256 + files
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

String _pubspecVersion() {
  final m = RegExp(
    r'^version:\s*(\S+)',
    multiLine: true,
  ).firstMatch(File('pubspec.yaml').readAsStringSync());
  return m!.group(1)!;
}

Future<int> main(List<String> args) async {
  if (args.isEmpty) {
    stderr.writeln(
      'usage: package_release <check-versions|checksum|manifest> ...',
    );
    return 64;
  }
  switch (args.first) {
    case 'check-versions':
      return _check(args.skip(1).toList());
    case 'checksum':
      return _checksum(args.skip(1).toList());
    case 'manifest':
      return _manifest(args.skip(1).toList());
  }
  stderr.writeln('unknown command ${args.first}');
  return 64;
}

Future<int> _check(List<String> a) async {
  final pub = _pubspecVersion();
  final src = RegExp(r"const String scannerVersion = '([^']+)'")
      .firstMatch(File('lib/src/cache.dart').readAsStringSync())
      ?.group(1);
  final extFile = File('../../extension/package.json');
  final ext = extFile.existsSync()
      ? (jsonDecode(extFile.readAsStringSync()) as Map)['scannerVersion']
      : null;
  String? exe;
  final i = a.indexOf('--exe');
  if (i >= 0) {
    final r = await Process.run(a[i + 1], <String>['--version']);
    exe = RegExp(r'\d+\.\d+\.\d+\S*').firstMatch('${r.stdout}')?.group(0);
  }
  stdout.writeln(
    'pubspec=$pub scannerVersion=$src exe=${exe ?? "(not checked)"} extension.scannerVersion=${ext ?? "(absent)"}',
  );
  var bad = false;
  if (src != pub) bad = true;
  if (exe != null && exe != pub) bad = true;
  if (ext == null) {
    stdout.writeln(
      '::warning::extension/package.json has no "scannerVersion" field (rule: extension bundles scanner X.Y.Z)',
    );
  } else if (ext != pub) {
    bad = true;
  }
  if (bad) stderr.writeln('::error::version mismatch (see line above)');
  return bad ? 1 : 0;
}

Future<int> _checksum(List<String> a) async {
  final f = File(a[0]);
  final ver = a[2], platform = a[3];
  final name =
      'saropa_scan-$ver-$platform${platform.startsWith('windows') ? '.exe' : ''}';
  Directory(a[1]).createSync(recursive: true);
  final out = f.copySync('${a[1]}/$name');
  final digest = sha256.convert(out.readAsBytesSync()).toString();
  File('${out.path.replaceAll(RegExp(r'\.exe$'), '')}.sha256')
      .writeAsStringSync('$digest  $name\n');
  stdout.writeln('$digest  $name');
  return 0;
}

Future<int> _manifest(List<String> a) async {
  final dir = Directory(a[0]);
  final ver = a[1], repo = a[2];
  final tag = 'scanner-v$ver';
  final assets = <String, Map<String, Object>>{};
  for (final s in dir.listSync().whereType<File>().where(
        (f) => f.path.endsWith('.sha256'),
      )) {
    final parts = s.readAsStringSync().trim().split(RegExp(r'\s+'));
    final file = File('${dir.path}/${parts[1]}');
    if (!file.existsSync()) {
      stderr.writeln('missing binary for ${s.path}');
      return 1;
    }
    final platform = parts[1]
        .replaceFirst('saropa_scan-$ver-', '')
        .replaceFirst(RegExp(r'\.exe$'), '');
    assets[platform] = <String, Object>{
      'file': parts[1],
      'url': 'https://github.com/$repo/releases/download/$tag/${parts[1]}',
      'sha256': parts[0],
      'size': file.lengthSync(),
    };
  }
  final manifest = <String, Object>{
    'version': ver,
    'tag': tag,
    'urlPattern':
        'https://github.com/$repo/releases/download/$tag/saropa_scan-$ver-{os}-{arch}{ext}',
    'assets': Map.fromEntries(
      assets.entries.toList()..sort((x, y) => x.key.compareTo(y.key)),
    ),
  };
  File('${dir.path}/saropa_scan-manifest.json').writeAsStringSync(
    '${const JsonEncoder.withIndent('  ').convert(manifest)}\n',
  );
  stdout.writeln('manifest: ${assets.length} assets');
  return assets.isEmpty ? 1 : 0;
}
