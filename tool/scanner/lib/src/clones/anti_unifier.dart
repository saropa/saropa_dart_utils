/// Anti-unification: derive a util signature from a cluster's occurrences.
library;

import 'block_extractor.dart';
import 'au/cluster_adapter.dart';
import 'au/proposal_types.dart';
import 'clone_models.dart';
import 'hashing.dart';

final RegExp _ident = RegExp(r'^[a-z_][A-Za-z0-9_]*$');
const Set<String> _reserved = <String>{
  'assert',
  'break',
  'case',
  'catch',
  'class',
  'const',
  'continue',
  'default',
  'do',
  'else',
  'enum',
  'extends',
  'false',
  'final',
  'finally',
  'for',
  'if',
  'in',
  'is',
  'new',
  'null',
  'rethrow',
  'return',
  'super',
  'switch',
  'this',
  'throw',
  'true',
  'try',
  'var',
  'void',
  'while',
  'with',
  'int',
  'double',
  'num',
  'bool',
  'dynamic',
  'late',
  'required',
  'static',
  'get',
  'set',
};

String _cap(String s) => s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);

List<String> _words(String name) {
  final r = RegExp(r'[A-Z]?[a-z0-9]+|[A-Z]+(?![a-z])');
  return r.allMatches(name).map((m) => m.group(0)!).toList();
}

/// Builds a [UtilSuggestion] for [cluster]. Returns null if impossible.
///
/// Token-level fast path: when all occurrences have the same token length the
/// differing token positions become parameters. When they do not (Type-3
/// clusters) the AST anti-unifier (`au/`) is asked first; its proposal is
/// converted to the legacy shape when it is not refused. The rich result is
/// available via [proposeForCluster] (see `finding_builder.dart`).
UtilSuggestion? suggestUtil(CloneCluster cluster, Map<String, FileUnit> files) {
  // A suggestion is a nicety: a malformed span in one cluster must never
  // abort the whole run (see the aves / rustdesk RangeError regression).
  try {
    return _suggestUtil(cluster, files);
  } on Object {
    return null;
  }
}

UtilSuggestion? _suggestUtil(
  CloneCluster cluster,
  Map<String, FileUnit> files,
) {
  final legacy = _suggestUtilTokens(cluster, files);
  final aligned = _isAligned(cluster, files);
  if (aligned) return legacy;
  final prop = proposeForCluster(cluster, files);
  if (prop != null &&
      !prop.isRefused &&
      prop.tier != ProposalTier.suppress &&
      prop.signature.isNotEmpty) {
    return proposalToSuggestion(prop);
  }
  return legacy;
}

bool _isAligned(CloneCluster cluster, Map<String, FileUnit> files) {
  final lens = <int>{};
  for (final b in cluster.blocks) {
    final f = files[b.file];
    if (f == null) return false;
    lens.add(sliceTokens(f.tokens, b.tokStart, b.tokEnd, struct: false).length);
  }
  return lens.length == 1;
}

UtilSuggestion? _suggestUtilTokens(
  CloneCluster cluster,
  Map<String, FileUnit> files,
) {
  final blocks = cluster.blocks;
  final first = blocks.first;
  final ffile = files[first.file];
  if (ffile == null) return null;

  final seqs = <List<String>>[
    for (final b in blocks)
      sliceTokens(files[b.file]!.tokens, b.tokStart, b.tokEnd, struct: false),
  ];
  final len = seqs.first.length;
  final aligned = seqs.every((s) => s.length == len);

  // --- holes ---
  final holeGroups = <String, List<int>>{}; // value-tuple -> positions
  if (aligned) {
    for (var i = 0; i < len; i++) {
      final base = seqs.first[i];
      if (seqs.any((s) => s[i] != base)) {
        final key = [for (final b in blocks) _tokText(files[b.file]!, b, i)]
            .join('\u0001');
        holeGroups.putIfAbsent(key, () => []).add(i);
      }
    }
  }

  final used = <String>{};
  String uniq(String base) {
    var n = base;
    var i = 2;
    while (used.contains(n) || _reserved.contains(n)) {
      n = '$base$i';
      i++;
    }
    used.add(n);
    return n;
  }

  final params = <CloneParameter>[];
  final holeNameAt = <int, String>{};
  var pIdx = 0;
  for (final entry in holeGroups.entries) {
    final pos = entry.value;
    final vals = entry.key.split('\u0001');
    final kinds = <String>{
      for (final b in blocks)
        files[b.file]!.tokens[b.tokStart + pos.first].litKind ?? 'dynamic',
    };
    String type;
    if (kinds.length == 1) {
      type = kinds.first;
    } else if (kinds.difference({'int', 'double'}).isEmpty) {
      type = 'num';
    } else {
      type = 'dynamic';
    }
    final name = uniq(
      _hintName(ffile, first, pos.first, pIdx, type == 'dynamic' ? '' : type),
    );
    pIdx++;
    params.add(CloneParameter(name: name, type: type, values: vals));
    for (final p in pos) {
      holeNameAt[p] = name;
    }
  }

  // --- free local inputs (statements / expressions) ---
  if (first.kind != BlockKind.function) {
    final declared = <String>{};
    final inputSeen = <String>{};
    for (var i = first.tokStart; i < first.tokEnd; i++) {
      final t = ffile.tokens[i];
      final l = t.local;
      if (l == null) continue;
      if (t.isDecl) {
        declared.add(l);
      } else if (!declared.contains(l) && inputSeen.add(l)) {
        params.add(
          CloneParameter(
            name: uniq(_ident.hasMatch(l) ? l : 'input${inputSeen.length}'),
            type: 'dynamic',
            values: [for (final _ in blocks) l],
          ),
        );
      }
    }
  }

  // --- name ---
  final name = _suggestName(cluster, files);

  // --- template text from first occurrence ---
  final edits = <(int, int, String)>[];
  for (final e in holeNameAt.entries) {
    final t = ffile.tokens[first.tokStart + e.key];
    edits.add((t.offset - first.offset, t.end - first.offset, e.value));
  }
  if (first.kind == BlockKind.function && first.nameOffset >= 0) {
    edits.add((
      first.nameOffset - first.offset,
      first.nameEnd - first.offset,
      name,
    ));
  }
  edits.sort((a, b) => b.$1.compareTo(a.$1));
  var bodyRel = first.kind == BlockKind.function
      ? first.bodyOffset - first.offset
      : 0;
  for (final e in edits) {
    if (e.$2 <= (first.bodyOffset - first.offset)) {
      bodyRel += e.$3.length - (e.$2 - e.$1);
    }
  }
  var text = ffile.source.substring(first.offset, first.end);
  for (final e in edits) {
    text = text.replaceRange(e.$1, e.$2, e.$3);
  }

  final holeParams = params
      .where((p) => p.values.any((v) => v != p.name))
      .toList();
  final paramList = params.map((p) => '${p.type} ${p.name}').join(', ');

  String signature;
  String body;
  var note = '';
  if (first.kind == BlockKind.function) {
    var header = text.substring(0, bodyRel);
    body = text.substring(bodyRel);
    if (params.isNotEmpty) {
      final extra = params.map((p) => '${p.type} ${p.name}');
      final close = header.lastIndexOf(')');
      if (close >= 0) {
        var j = close - 1;
        while (j >= 0 && header[j].trim().isEmpty) {
          j--;
        }
        final c = j >= 0 ? header[j] : '(';
        if (c == '(') {
          header = header.replaceRange(close, close, extra.join(', '));
        } else if (c == '}') {
          header = header.replaceRange(
            j,
            j,
            ', ${params.map((p) => 'required ${p.type} ${p.name}').join(', ')}',
          );
        } else if (c == ']') {
          note = 'Add parameters (${extra.join(', ')}) manually.';
        } else {
          header = header.replaceRange(close, close, ', ${extra.join(', ')}');
        }
      }
    }
    signature = header.trim();
    body = body.trim();
  } else if (first.kind == BlockKind.expression) {
    signature = 'dynamic $name($paramList)';
    body = '=> $text;';
  } else {
    signature = 'void $name($paramList)';
    body =
        '{\n$text\n  // TODO: return the computed value if callers need one.\n}';
  }

  if (!aligned) {
    note =
        'Occurrences differ structurally (Type-3); parameters could not be '
        'inferred automatically. ${cluster.nearMiss ? 'Review the diffs.' : ''}';
  }

  // --- extension form ---
  var ext = '';
  if (holeParams.isNotEmpty || params.isNotEmpty) {
    final p0 = params.first;
    const recv = <String>{'String', 'int', 'double', 'num', 'bool'};
    if (recv.contains(p0.type) && first.kind != BlockKind.function) {
      final rest = params.skip(1).map((p) => '${p.type} ${p.name}').join(', ');
      final inner = first.kind == BlockKind.expression
          ? '    final ${p0.name} = this;\n    return $text;'
          : '    final ${p0.name} = this;\n$text';
      ext =
          'extension ${_cap(name)}On${_cap(p0.type)} on ${p0.type} {\n'
          '  dynamic $name($rest) {\n$inner\n  }\n}';
    }
  }

  return UtilSuggestion(
    name: name,
    signature: signature,
    body: body,
    parameters: params,
    extensionForm: ext,
    note: note.trim(),
  );
}

String _tokText(FileUnit f, CloneBlock b, int i) {
  final t = f.tokens[b.tokStart + i];
  return f.source.substring(t.offset, t.end).replaceAll('\u0001', ' ');
}

String _hintName(FileUnit f, CloneBlock b, int pos, int idx, String kind) {
  String text(int i) {
    final t = f.tokens[b.tokStart + i];
    return f.source.substring(t.offset, t.end);
  }

  String fallback() => switch (kind) {
    'int' => 'count$idx',
    'double' => 'factor$idx',
    'String' => 'text$idx',
    'bool' => 'flag$idx',
    _ => 'value$idx',
  };
  final id = RegExp(r'^[a-zA-Z_]\w*$');
  if (pos >= 2 && text(pos - 1) == '(' && id.hasMatch(text(pos - 2))) {
    final c = text(pos - 2);
    final n = '${c[0].toLowerCase()}${c.substring(1)}Arg';
    if (_ident.hasMatch(n)) return n;
  }
  if (pos >= 2 && text(pos - 1) == ':' && id.hasMatch(text(pos - 2))) {
    final n = text(pos - 2);
    if (_ident.hasMatch(n) && !_reserved.contains(n)) return n;
  }
  return fallback();
}

String _suggestName(CloneCluster c, Map<String, FileUnit> files) {
  final names = <String>{
    for (final b in c.blocks)
      if (b.enclosingName != null) b.enclosingName!,
  };
  if (c.blocks.first.kind == BlockKind.function) {
    if (names.length == 1 && _ident.hasMatch(names.first)) return names.first;
    if (names.length > 1) {
      final ws = names.map(_words).toList();
      final common = <String>[];
      for (var i = 0; i < ws.first.length; i++) {
        final w = ws.first[i];
        if (ws.every((x) => x.length > i && x[i] == w)) {
          common.add(w);
        } else {
          break;
        }
      }
      if (common.isNotEmpty) {
        final joined = common.join();
        return 'shared${_cap(joined)}';
      }
    }
  }
  // First callee in the first occurrence.
  final f = files[c.blocks.first.file]!;
  final b = c.blocks.first;
  for (var i = b.tokStart; i + 1 < b.tokEnd; i++) {
    final t = f.tokens[i];
    if (t.exact.startsWith('id:') && f.tokens[i + 1].exact == '(') {
      final id = t.exact.substring(3);
      if (_ident.hasMatch(id)) return 'shared${_cap(id)}';
    }
  }
  return 'sharedBlock';
}
