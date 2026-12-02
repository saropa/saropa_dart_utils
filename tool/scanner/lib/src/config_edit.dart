/// Comment-preserving edits of the `exclude:` list in saropa_scan.yaml.
///
/// Works on the text line by line instead of re-serialising the YAML, so
/// comments, ordering and unrelated keys are left untouched.
library;

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

import 'config.dart';
import 'json_access.dart';

final RegExp _keyLine = RegExp(r'^exclude\s*:(.*)$');
final RegExp _plainSafe = RegExp(r'^[A-Za-z0-9_./\-]+$');

String _quote(String g) {
  if (_plainSafe.hasMatch(g)) return g;
  return '"${g.replaceAll('\\', '\\\\').replaceAll('"', '\\"')}"';
}

/// Value of a block item line (`  - "x"  # c`), or null when it is not an item.
String? _itemValue(String line) {
  final m = RegExp(r'^\s*-\s+(.*)$').firstMatch(line);
  if (m == null) return null;
  return _scalar(m.group(1)!);
}

/// Parses one scalar, dropping a trailing comment and quotes.
String _scalar(String raw) {
  final t = raw.trim();
  if (t.startsWith('"') || t.startsWith("'")) {
    final q = t[0];
    final sb = StringBuffer();
    for (var i = 1; i < t.length; i++) {
      final c = t[i];
      if (q == '"' && c == '\\' && i + 1 < t.length) {
        sb.write(t[++i]);
      } else if (c == q) {
        if (q == "'" && i + 1 < t.length && t[i + 1] == "'") {
          sb.write("'");
          i++;
        } else {
          break;
        }
      } else {
        sb.write(c);
      }
    }
    return sb.toString();
  }
  final h = t.indexOf(' #');
  return (h < 0 ? t : t.substring(0, h)).trim();
}

/// Splits the inside of a flow list on top-level commas.
List<String> _splitFlow(String inner) {
  final out = <String>[];
  final sb = StringBuffer();
  String? q;
  for (var i = 0; i < inner.length; i++) {
    final c = inner[i];
    if (q != null) {
      sb.write(c);
      if (c == '\\' && q == '"' && i + 1 < inner.length) {
        sb.write(inner[++i]);
      } else if (c == q) {
        q = null;
      }
    } else if (c == '"' || c == "'") {
      q = c;
      sb.write(c);
    } else if (c == ',') {
      out.add(sb.toString());
      sb.clear();
    } else {
      sb.write(c);
    }
  }
  if (sb.toString().trim().isNotEmpty) out.add(sb.toString());
  return out.map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
}

/// Location of the `exclude:` block in [lines].
class _Block {
  _Block(
    this.keyLine,
    this.flow,
    this.lastItem,
    this.itemIndent,
    this.itemLines,
  );
  final int keyLine;

  /// True when the value is an inline list on the key line.
  final bool flow;
  final int lastItem;
  final String itemIndent;
  final List<int> itemLines;
}

_Block? _find(List<String> lines) {
  for (var i = 0; i < lines.length; i++) {
    final m = _keyLine.firstMatch(lines[i]);
    if (m == null) continue;
    final rest = m.group(1)!.trim();
    if (rest.startsWith('[')) return _Block(i, true, i, '  ', const <int>[]);
    final items = <int>[];
    var indent = '  ';
    for (var j = i + 1; j < lines.length; j++) {
      final l = lines[j];
      if (l.trim().isEmpty || l.trimLeft().startsWith('#')) continue;
      if (_itemValue(l) != null) {
        if (items.isEmpty) indent = RegExp(r'^\s*').stringMatch(l) ?? '  ';
        items.add(j);
      } else {
        break;
      }
    }
    return _Block(i, false, items.isEmpty ? i : items.last, indent, items);
  }
  return null;
}

/// Globs listed under `exclude:` in [file] (user entries only, no built-in defaults).
List<String> readExcludes(File file) {
  if (!file.existsSync()) return <String>[];
  final doc = loadYaml(file.readAsStringSync());
  if (doc is! YamlMap) return <String>[];
  // jsonOpt: null unless `exclude` is a YAML list.
  final YamlList? list = jsonOpt<YamlList>(doc, 'exclude');
  if (list == null) return <String>[];
  return <String>[for (final e in list) '$e'];
}

/// Adds [glob] to `exclude:`. Returns false when it was already present.
bool addExclude(File file, String glob) {
  final existing = readExcludes(file);
  if (existing.contains(glob)) return false;
  final text = file.existsSync() ? file.readAsStringSync() : '';
  final nl = text.contains('\r\n') ? '\r\n' : '\n';
  final lines = text.isEmpty ? <String>[] : text.split(RegExp(r'\r?\n'));
  if (lines.isNotEmpty && lines.last.isEmpty) lines.removeLast();
  final b = _find(lines);
  if (b == null) {
    lines
      ..add('exclude:')
      ..add('  - ${_quote(glob)}');
  } else if (b.flow) {
    final m = RegExp(r'^(exclude\s*:\s*)\[(.*)\](\s*(?:#.*)?)$')
        .firstMatch(lines[b.keyLine]);
    if (m == null) {
      throw const FormatException(
        'Unsupported multi-line flow list for exclude:; use a block list.',
      );
    }
    final items = _splitFlow(m.group(2)!)..add(_quote(glob));
    lines[b.keyLine] = '${m.group(1)}[${items.join(', ')}]${m.group(3)}';
  } else {
    final rest = _keyLine.firstMatch(lines[b.keyLine])!.group(1)!.trim();
    if (rest.isNotEmpty && !rest.startsWith('#'))
      throw const FormatException('exclude: is not a list.');
    lines.insert(b.lastItem + 1, '${b.itemIndent}- ${_quote(glob)}');
  }
  file.parent.createSync(recursive: true);
  file.writeAsStringSync('${lines.join(nl)}$nl');
  return true;
}

/// Removes [glob] from `exclude:`. Returns false when it was not present.
bool removeExclude(File file, String glob) {
  if (!file.existsSync()) return false;
  final text = file.readAsStringSync();
  final nl = text.contains('\r\n') ? '\r\n' : '\n';
  final trailing = text.endsWith('\n');
  final lines = text.split(RegExp(r'\r?\n'));
  if (trailing && lines.last.isEmpty) lines.removeLast();
  final b = _find(lines);
  if (b == null) return false;
  var removed = false;
  if (b.flow) {
    final m = RegExp(r'^(exclude\s*:\s*)\[(.*)\](\s*(?:#.*)?)$')
        .firstMatch(lines[b.keyLine]);
    if (m == null) return false;
    final items = _splitFlow(m.group(2)!);
    final kept = items.where((e) => _scalar(e) != glob).toList();
    removed = kept.length != items.length;
    if (removed)
      lines[b.keyLine] = '${m.group(1)}[${kept.join(', ')}]${m.group(3)}';
  } else {
    final drop = b.itemLines
        .where((i) => _itemValue(lines[i]) == glob)
        .toList();
    removed = drop.isNotEmpty;
    for (final i in drop.reversed) {
      lines.removeAt(i);
    }
    if (removed && drop.length == b.itemLines.length) {
      final m = _keyLine.firstMatch(lines[b.keyLine])!;
      final cm = RegExp(r'#.*$').firstMatch(m.group(1)!);
      lines[b.keyLine] = 'exclude: []${cm == null ? '' : '  ${cm.group(0)}'}';
    }
  }
  if (removed) file.writeAsStringSync('${lines.join(nl)}${trailing ? nl : ''}');
  return removed;
}

/// Path of the config file for [root] (or explicit [path]).
File configFileFor(String root, {String? path}) =>
    File(path ?? p.join(root, configFileName));
