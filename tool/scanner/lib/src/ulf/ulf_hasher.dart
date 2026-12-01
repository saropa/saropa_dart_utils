/// Single-pass, bottom-up Unified Logic Fingerprint hasher.
///
/// For every recorded node n and level L in {L0 exact, L1 alpha+holes,
/// L2 +literals abstracted, L3 +names/types abstracted} computes a 128-bit
/// H_L(n) = hash(kind, level payload, ordered child hashes [+ hole mapping]).
///
/// Alpha-equivalence ("hashing modulo alpha", first-occurrence-in-subtree
/// scheme): every node keeps the ordered list of its FREE variables (by first
/// occurrence). A child's hash is computed against the child's own numbering
/// 0..k-1 of its holes; the parent mixes, per child, the mapping
/// child-hole -> parent-hole. Binders (declarations) are flagged D and removed
/// from the exported list at scope-closing nodes. So H(subtree) never depends
/// on enclosing scope, and renaming any bound/free variable consistently keeps
/// the hash. Cost: O(sum over nodes of #free vars), measured in the report.
library;

import 'dart:typed_data';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/syntactic_entity.dart';
import 'package:analyzer/dart/ast/token.dart';

import 'hash128.dart';
import 'node_table.dart';
import 'ulf_options.dart';

/// Library member registered for library matching.
class UlfMember {
  UlfMember({
    required this.name,
    required this.owner,
    required this.params,
    required this.isExtension,
    required this.isStatic,
    required this.file,
    required this.bodyStart,
    required this.bodyEnd,
    required this.single,
    required this.retStart,
    required this.retEnd,
    required this.stmtCount,
    required this.stmtStart,
    required this.stmtEnd,
  });
  final String name;
  final String owner;
  final List<String> params;
  final bool isExtension;
  final bool isStatic;
  final int file;
  final int bodyStart, bodyEnd;
  final bool single; // body is `=> expr`
  final int retStart, retEnd; // `return expr;` single-statement body (else -1)
  final int stmtCount;
  final int stmtStart, stmtEnd;

  /// Resolved node indices (filled at end of file); -1 if absent.
  int bodyNode = -1; // block / expression
  int retNode = -1; // returned expression of a single-return body
  int seqNode = -1; // statement window covering the whole block (>=2 stmts) or the single stmt
  String get label => owner.isEmpty ? name : '$owner.$name';
}

class _Kind {
  _Kind(this.id, this.name, this.seed, this.record, this.closing);
  final int id;
  final String name;
  final int seed;
  final bool record;
  final bool closing;
}

const Set<String> _lowerTypes = <String>{
  'int',
  'double',
  'num',
  'bool',
  'dynamic',
  'void',
  'identical',
  'print',
};

/// Members commonly called unqualified inside extensions on core types.
const Set<String> kCoreMembers = <String>{
  'length',
  'isEmpty',
  'isNotEmpty',
  'first',
  'last',
  'single',
  'runes',
  'codeUnits',
  'hashCode',
  'trim',
  'trimLeft',
  'trimRight',
  'substring',
  'split',
  'contains',
  'startsWith',
  'endsWith',
  'toLowerCase',
  'toUpperCase',
  'replaceAll',
  'replaceFirst',
  'indexOf',
  'lastIndexOf',
  'codeUnitAt',
  'padLeft',
  'padRight',
  'sublist',
  'where',
  'map',
  'toList',
  'toSet',
  'any',
  'every',
  'fold',
  'reduce',
  'skip',
  'take',
  'join',
  'elementAt',
  'isNaN',
  'isFinite',
  'abs',
  'round',
  'floor',
  'ceil',
  'toInt',
  'toDouble',
  'toString',
  'compareTo',
  'keys',
  'values',
  'entries',
  'containsKey',
  'add',
  'remove',
  'addAll',
  'isNegative',
  'sign',
  'year',
  'month',
  'day',
  'hour',
  'minute',
  'second',
  'difference',
  'isBefore',
  'isAfter',
  'millisecondsSinceEpoch',
  'inMilliseconds',
  'inSeconds',
};

class UlfHasher {
  UlfHasher(this.table, [this.opt = const UlfOptions()]) {
    for (var i = 0; i < 64; i++) {
      _pa[i] = (_splitmix(i * 2 + 1)) | 1;
      _pb[i] = _splitmix(i * 2 + 2);
    }
    _kVar = hashString('#Var');
    _kBinder = hashString('#Binder');
    _kName = hashString('#Name');
    _kTok = hashString('#Tok');
    _kSeq = hashString('SEQ');
    _thisId = _intern('this');
    _kindsById.add(_Kind(0, '?', 0, false, false));
    _kindsById.add(_Kind(kKindSeq, 'SEQ', _kSeq, true, false));
  }

  final NodeTable table;
  final UlfOptions opt;

  // ---- symbol table / kinds -------------------------------------------------
  final Map<String, int> _names = <String, int>{};
  final List<String> nameList = <String>[];
  Int64List _nameHash = Int64List(4096);
  final Map<Type, _Kind> _kinds = <Type, _Kind>{};
  final List<_Kind> _kindsById = <_Kind>[];
  final Map<String, int> _kindByName = <String, int>{};
  String kindName(int id) => _kindsById[id].name;

  int _intern(String s) {
    final e = _names[s];
    if (e != null) return e;
    final id = nameList.length;
    _names[s] = id;
    nameList.add(s);
    if (id >= _nameHash.length) {
      _nameHash = Int64List(_nameHash.length * 2)..setRange(0, id, _nameHash);
    }
    _nameHash[id] = hashString(s);
    return id;
  }

  String nameOf(int id) => nameList[id];

  late final int _kVar, _kBinder, _kName, _kTok, _kSeq, _thisId;
  static const int _abstractName = 0x5bd1e9955bd1e995;
  static const int _defAbs = 0x2545F4914F6CDD1D;
  static const int _litInt = 0x1111111111111111;
  static const int _litDbl = 0x2222222222222222;
  static const int _litStr = 0x3333333333333333;
  static const int _litBool = 0x4444444444444444;

  _Kind _kindOf(AstNode n) {
    final t = n.runtimeType;
    final k = _kinds[t];
    if (k != null) return k;
    var name = t.toString();
    if (name.endsWith('Impl')) name = name.substring(0, name.length - 4);
    if (name == 'PrefixedIdentifier' || name == 'PropertyAccess') name = 'Prop';
    final record =
        n is! SimpleIdentifier &&
        (n is Statement ||
            n is Expression ||
            n is CollectionElement ||
            n is FunctionBody ||
            n is ClassMember ||
            n is NamedCompilationUnitMember ||
            n is SwitchMember ||
            n is CatchClause ||
            n is VariableDeclaration ||
            n is SwitchExpressionCase);
    final closing =
        n is Block ||
        n is SwitchMember ||
        n is ForStatement ||
        n is ForElement ||
        n is CatchClause ||
        n is FunctionExpression ||
        n is MethodDeclaration ||
        n is ConstructorDeclaration ||
        n is FieldDeclaration ||
        n is TopLevelVariableDeclaration ||
        n is NamedCompilationUnitMember ||
        n is SwitchExpressionCase ||
        n is IfStatement ||
        n is IfElement ||
        n is WhileStatement;
    var id = _kindByName[name];
    if (id == null) {
      id = _kindsById.length;
      _kindByName[name] = id;
      _kindsById.add(_Kind(id, name, hashString(name), record, closing));
    }
    final kk = _kindsById[id];
    _kinds[t] = kk;
    return kk;
  }

  // ---- per-depth frames -------------------------------------------------------
  int _cap = 2048;
  Int64List _acc = Int64List(2048 * 8);
  Int32List _fvBase = Int32List(2048);
  Int32List _ul = Int32List(2048);
  Int32List _tokc = Int32List(2048);
  Int32List _pendBase = Int32List(2048);
  Int32List _scopeMark = Int32List(2048);
  int _depth = -1;
  Int32List _fv = Int32List(1 << 16);
  int _fvTop = 0;
  final Int64List _rH = Int64List(8);
  int _rTok = 0;
  final Int64List _p = Int64List(4);
  String _pTxt = '';
  String _rCanon = '';
  final IntBuf _pend = IntBuf();
  Int32List _scope = Int32List(1024);
  int _scopeLen = 0;

  // per-file context
  int _file = 0;
  int _libFlag = 0;
  bool _implicitThis = false;
  final Set<int> _prefixes = <int>{};

  // debug canonical strings
  final List<String> canon = <String>[];
  final List<StringBuffer?> _sb = List<StringBuffer?>.filled(
    0,
    null,
    growable: true,
  );

  // library members
  final List<UlfMember> members = <UlfMember>[];
  final List<UlfMember> _fileMembers = <UlfMember>[];

  // fuzzy
  final Int64List _pa = Int64List(64);
  final Int64List _pb = Int64List(64);
  Uint32List _sigAcc = Uint32List(2048 * 64);
  Uint8List _sigDirty = Uint8List(2048);
  final Map<int, int> sigOf = <int, int>{}; // node -> offset in sigPool
  final List<int> sigPool = <int>[]; // flattened (kept as Dart ints, few nodes)

  /// Stats.
  int visited = 0;
  int maxDepthSeen = 0;
  int fvMergeSteps = 0;

  static int _splitmix(int x) {
    var z = x * 0x9E3779B97F4A7C15 + 0x1234567;
    z = (z ^ (z >>> 30)) * -0x40a7b892e31b1a47;
    z = (z ^ (z >>> 27)) * -0x6b2fb644ecceee15;
    return z ^ (z >>> 31);
  }

  void _grow() {
    final nc = _cap * 2;
    Int32List g32(Int32List a) => Int32List(nc)..setRange(0, a.length, a);
    _acc = Int64List(nc * 8)..setRange(0, _acc.length, _acc);
    _fvBase = g32(_fvBase);
    _ul = g32(_ul);
    _tokc = g32(_tokc);
    _pendBase = g32(_pendBase);
    _scopeMark = g32(_scopeMark);
    _sigAcc = Uint32List(nc * 64)..setRange(0, _sigAcc.length, _sigAcc);
    _sigDirty = Uint8List(nc)..setRange(0, _sigDirty.length, _sigDirty);
    _cap = nc;
  }

  void _ensureFv(int extra) {
    final need = _fvTop + extra;
    if (need > _fv.length) {
      var c = _fv.length * 2;
      while (c < need) {
        c *= 2;
      }
      _fv = Int32List(c)..setRange(0, _fvTop, _fv);
    }
  }

  // ---- public API ---------------------------------------------------------------

  /// Hashes every top-level declaration of [unit]. Returns first node index of file.
  int addUnit(
    CompilationUnit unit, {
    required int fileId,
    required String source,
    bool lib = false,
  }) {
    _file = fileId;
    _libFlag = lib ? 1 : 0;
    _fileMembers.clear();
    _prefixes.clear();
    for (final d in unit.directives) {
      if (d is ImportDirective && d.prefix != null)
        _prefixes.add(_intern(d.prefix!.name));
    }
    final first = table.length;
    for (final d in unit.declarations) {
      _depth = -1;
      _fvTop = 0;
      _scopeLen = 0;
      _pend.length = 0;
      _implicitThis = false;
      _visit(d);
      // roots keep parent -1
    }
    // depth fix-up: parent index > child index, so descending order works.
    for (var i = table.length - 1; i >= first; i--) {
      final p = table.parent[i];
      table.depth[i] = p < 0 ? 0 : table.depth[p] + 1;
    }
    if (lib && _fileMembers.isNotEmpty) _resolveMembers(first);
    return first;
  }

  void _resolveMembers(int first) {
    final range = <int, int>{};
    final seqs = <int, int>{};
    for (var i = first; i < table.length; i++) {
      final key = table.start[i] * 4294967296 + table.end[i];
      if (table.kind[i] == kKindSeq) {
        seqs.putIfAbsent(key, () => i);
      } else {
        range.putIfAbsent(key, () => i); // smallest index = innermost
      }
    }
    for (final m in _fileMembers) {
      m.bodyNode = range[m.bodyStart * 4294967296 + m.bodyEnd] ?? -1;
      if (m.retStart >= 0)
        m.retNode = range[m.retStart * 4294967296 + m.retEnd] ?? -1;
      if (m.stmtCount >= 2) {
        m.seqNode = seqs[m.stmtStart * 4294967296 + m.stmtEnd] ?? -1;
      } else if (m.stmtCount == 1) {
        m.seqNode = range[m.stmtStart * 4294967296 + m.stmtEnd] ?? -1;
      }
      members.add(m);
    }
  }

  // ---- frame primitives ------------------------------------------------------------

  void _begin(int kindSeed, [String kindLabel = '']) {
    final d = ++_depth;
    if (d + 2 >= _cap) _grow();
    if (d > maxDepthSeen) maxDepthSeen = d;
    final b = d * 8;
    for (var l = 0; l < kLevels; l++) {
      _acc[b + 2 * l] = mixA(kLaneAInit + l, kindSeed);
      _acc[b + 2 * l + 1] = mixB(kLaneBInit + l * 7919, kindSeed);
    }
    _fvBase[d] = _fvTop;
    _ul[d] = 0;
    _tokc[d] = 0;
    _pendBase[d] = _pend.length;
    _scopeMark[d] = _scopeLen;
    _sigDirty[d] = 0;
    if (opt.debugCanon) {
      while (_sb.length <= d) {
        _sb.add(null);
      }
      _sb[d] = StringBuffer('($kindLabel');
    }
  }

  /// Mixes the token payload register [_p] into levels >= [from].
  void _mixPay(int from, [int to = kLevels]) {
    final d = _depth;
    final b = d * 8;
    for (var l = from; l < to; l++) {
      _acc[b + 2 * l] = mixA(_acc[b + 2 * l], _p[l]);
      _acc[b + 2 * l + 1] = mixB(_acc[b + 2 * l + 1], _p[l]);
    }
    _tokc[d]++;
    if (opt.debugCanon && from <= 1 && to > 1) _sb[d]!.write(' $_pTxt');
  }

  /// Folds the just-visited child (registers + fv list at [cs, _fvTop)) into the frame.
  void _mixChild(int cs, {bool onlyL0 = false}) {
    final d = _depth;
    final b = d * 8;
    final top = onlyL0 ? 1 : kLevels;
    for (var l = 0; l < top; l++) {
      _acc[b + 2 * l] = mixA(_acc[b + 2 * l], _rH[2 * l]);
      _acc[b + 2 * l + 1] = mixB(_acc[b + 2 * l + 1], _rH[2 * l + 1]);
    }
    final u0 = _fvBase[d];
    var ulc = _ul[d];
    final dbg = opt.debugCanon && !onlyL0;
    if (dbg) _sb[d]!.write(' $_rCanon@[');
    for (var r = cs; r < _fvTop; r += 2) {
      final nameId = _fv[r];
      final info = _fv[r + 1];
      var idx = -1;
      for (var q = 0; q < ulc; q++) {
        if (_fv[u0 + 2 * q] == nameId) {
          idx = q;
          break;
        }
      }
      fvMergeSteps += ulc;
      if (idx < 0) {
        idx = ulc;
        _fv[u0 + 2 * ulc] = nameId;
        _fv[u0 + 2 * ulc + 1] = info;
        ulc++;
      } else {
        _fv[u0 + 2 * idx + 1] |= info & 3;
      }
      if (!onlyL0) {
        final m = idx + 1;
        for (var l = 1; l < kLevels; l++) {
          _acc[b + 2 * l] = mixA(_acc[b + 2 * l], m);
          _acc[b + 2 * l + 1] = mixB(_acc[b + 2 * l + 1], m);
        }
        if (dbg) _sb[d]!.write('$idx,');
      }
    }
    if (dbg) _sb[d]!.write(']');
    _ul[d] = ulc;
    _fvTop = u0 + 2 * ulc;
    _tokc[d] += _rTok;
  }

  /// Finishes the frame; result in registers + fv list [fvBase, _fvTop).
  void _end(bool closing) {
    final d = _depth;
    final b = d * 8;
    final u0 = _fvBase[d];
    var ulc = _ul[d];
    if (closing) {
      var w = 0;
      for (var q = 0; q < ulc; q++) {
        if ((_fv[u0 + 2 * q + 1] & 1) == 0) {
          _fv[u0 + 2 * w] = _fv[u0 + 2 * q];
          _fv[u0 + 2 * w + 1] = _fv[u0 + 2 * q + 1];
          w++;
        }
      }
      ulc = w;
      _scopeLen = _scopeMark[d];
    }
    _fvTop = u0 + 2 * ulc;
    for (var l = 0; l < kLevels; l++) {
      _rH[2 * l] = finA(_acc[b + 2 * l]);
      _rH[2 * l + 1] = finB(_acc[b + 2 * l + 1]);
    }
    _rTok = _tokc[d];
    if (opt.debugCanon) {
      _sb[d]!.write(')');
      _rCanon = _sb[d].toString();
    }
    _depth--;
  }

  // ---- leaves ----------------------------------------------------------------------

  void _setLeaf(int seed, int p0, int p1, int p2, int p3) {
    final pays = [p0, p1, p2, p3];
    for (var l = 0; l < kLevels; l++) {
      var a = mixA(kLaneAInit + l, seed);
      var bb = mixB(kLaneBInit + l * 7919, seed);
      a = mixA(a, pays[l]);
      bb = mixB(bb, pays[l]);
      _rH[2 * l] = finA(a);
      _rH[2 * l + 1] = finB(bb);
    }
    _rTok = 1;
  }

  /// Variable reference or declaration leaf; pushes one fv entry.
  void _leafVar(int nameId, int offset, bool local, bool decl) {
    final nh = _nameHash[nameId];
    _setLeafFast(decl ? _kBinder : _kVar, nh);
    _ensureFv(2);
    _fv[_fvTop] = nameId;
    _fv[_fvTop + 1] = (offset << 2) | (decl ? 1 : 0) | (local ? 2 : 0);
    _fvTop += 2;
    if (opt.debugCanon) _rCanon = decl ? 'B' : 'V';
  }

  void _setLeafFast(int seed, int nameHash) {
    // L0 carries the exact name; L1..L3 only the role (name abstracted into the hole).
    for (var l = 0; l < kLevels; l++) {
      final pay = l == 0 ? nameHash : 0;
      _rH[2 * l] = finA(mixA(mixA(kLaneAInit + l, seed), pay));
      _rH[2 * l + 1] = finB(mixB(mixB(kLaneBInit + l * 7919, seed), pay));
    }
    _rTok = 1;
  }

  void _leafName(int nameId) {
    final nh = _nameHash[nameId];
    _setLeaf(_kName, nh, nh, nh, _abstractName);
    if (opt.debugCanon) _rCanon = 'N:${nameList[nameId]}';
  }

  // ---- scope -------------------------------------------------------------------------

  void _scopePush(int nameId) {
    if (_scopeLen == _scope.length) {
      _scope = Int32List(_scope.length * 2)..setRange(0, _scopeLen, _scope);
    }
    _scope[_scopeLen++] = nameId;
  }

  bool _inScope(int nameId) {
    for (var i = _scopeLen - 1; i >= 0; i--) {
      if (_scope[i] == nameId) return true;
    }
    return false;
  }

  static bool _looksVar(String s) {
    var i = 0;
    while (i < s.length && s.codeUnitAt(i) == 0x5f) {
      i++;
    }
    if (i >= s.length) return true;
    final c = s.codeUnitAt(i);
    if (c < 0x61 || c > 0x7a) return false;
    return !_lowerTypes.contains(s);
  }

  // ---- visiting ----------------------------------------------------------------------

  void _visit(AstNode n) {
    visited++;
    if (n is SimpleIdentifier) {
      _visitIdent(n);
      return;
    }
    if (n is ParenthesizedExpression) {
      _visit(n.expression);
      return;
    }
    if (n is ThisExpression) {
      _leafVar(_thisId, n.offset, true, false);
      return;
    }
    final ki = _kindOf(n);
    final isLibMember =
        _libFlag == 1 &&
        (n is MethodDeclaration ||
            (n is FunctionDeclaration && n.parent is CompilationUnit));
    final savedImplicit = _implicitThis;
    if (isLibMember) {
      _registerMember(n);
      if (n is MethodDeclaration &&
          n.parent is ExtensionDeclaration &&
          !n.isStatic &&
          opt.implicitThis) {
        _implicitThis = true;
      }
    }
    _begin(ki.seed, ki.name);
    final d = _depth;
    if (n is Block) {
      _visitSeqOwner(n.statements, null);
    } else {
      _visitGeneric(n);
    }
    // note: _visitGeneric may recurse; frame d is still current here
    _end(ki.closing);
    _implicitThis = savedImplicit;
    _afterNode(n, ki, d);
  }

  void _visitGeneric(AstNode n) {
    Iterable<SyntacticEntity> ents = n.childEntities;
    if (opt.nullSwap && n is BinaryExpression && n.leftOperand is NullLiteral) {
      final t = n.operator.type;
      if (t == TokenType.EQ_EQ || t == TokenType.BANG_EQ) {
        ents = <SyntacticEntity>[n.rightOperand, n.operator, n.leftOperand];
      }
    }
    final declLike =
        opt.normalizeDecls &&
        (n is VariableDeclarationList ||
            n is SimpleFormalParameter ||
            n is DeclaredIdentifier);
    List<Statement>? seqStmts;
    AstNode? skipUntil;
    if (n is SwitchMember) {
      seqStmts = n.statements;
    }
    for (final e in ents) {
      if (skipUntil != null) {
        if (identical(e, skipUntil)) skipUntil = null;
        continue;
      }
      if (e is AstNode) {
        if (e is Annotation || e is Comment) continue;
        if (seqStmts != null &&
            seqStmts.isNotEmpty &&
            identical(e, seqStmts.first)) {
          _visitSeqOwner(seqStmts, n);
          skipUntil = seqStmts.last;
          if (identical(seqStmts.first, seqStmts.last)) skipUntil = null;
          continue;
        }
        if (_implicitThis &&
            n is MethodInvocation &&
            n.target == null &&
            identical(e, n.methodName)) {
          final nm = n.methodName.name;
          if (kCoreMembers.contains(nm) && !_inScope(_intern(nm))) {
            final cs0 = _fvTop;
            _leafVar(_thisId, e.offset, true, false);
            _mixChild(cs0);
            _p[0] = _p[1] = _p[2] = _p[3] = hashString('.') ^ _kTok;
            _pTxt = '.';
            _mixPay(0);
          }
        }
        final cs = _fvTop;
        _visit(e);
        final onlyL0 = declLike && e is TypeAnnotation;
        _mixChild(cs, onlyL0: onlyL0);
      } else if (e is Token) {
        _tokenEntity(n, e, declLike);
      }
    }
  }

  /// The token naming the variable a binder node declares (null for other nodes).
  static Token? _binderOf(AstNode n) {
    if (n is VariableDeclaration) return n.name;
    if (n is SimpleFormalParameter) return n.name;
    if (n is FieldFormalParameter) return n.name;
    if (n is SuperFormalParameter) return n.name;
    if (n is FunctionTypedFormalParameter) return n.name;
    if (n is CatchClauseParameter) return n.name;
    if (n is DeclaredVariablePattern) return n.name;
    if (n is DeclaredIdentifier) return n.name;
    if (n is FunctionDeclaration && n.parent is FunctionDeclarationStatement)
      return n.name;
    return null;
  }

  void _tokenEntity(AstNode n, Token t, bool declLike) {
    final bt = _binderOf(n);
    if (bt != null && identical(bt, t)) {
      final nameId = _intern(t.lexeme);
      final cs = _fvTop;
      _scopePush(nameId);
      _leafVar(nameId, t.offset, true, true);
      _mixChild(cs);
      return;
    }
    switch (t.type) {
      case TokenType.COMMA:
      case TokenType.SEMICOLON:
      case TokenType.OPEN_PAREN:
      case TokenType.CLOSE_PAREN:
      case TokenType.OPEN_CURLY_BRACKET:
      case TokenType.CLOSE_CURLY_BRACKET:
      case TokenType.OPEN_SQUARE_BRACKET:
      case TokenType.CLOSE_SQUARE_BRACKET:
        return;
      case TokenType.IDENTIFIER:
        _identToken(n, t);
        return;
      case TokenType.STRING:
        {
          final String v = n is SimpleStringLiteral
              ? n.value
              : n is InterpolationString
              ? n.value
              : t.lexeme;
          final h = hashString(v);
          _p[0] = _p[1] = h;
          _p[2] = _p[3] = _litStr;
          _pTxt = 'S:$v';
          _mixPay(0);
          return;
        }
      case TokenType.INT:
      case TokenType.HEXADECIMAL:
        {
          final h = hashString(t.lexeme);
          _p[0] = _p[1] = h;
          _p[2] = _p[3] = _litInt;
          _pTxt = 'I:${t.lexeme}';
          _mixPay(0);
          return;
        }
      case TokenType.DOUBLE:
        {
          final h = hashString(t.lexeme);
          _p[0] = _p[1] = h;
          _p[2] = _p[3] = _litDbl;
          _pTxt = 'D:${t.lexeme}';
          _mixPay(0);
          return;
        }
      default:
        break;
    }
    final lex = t.lexeme;
    if (declLike && (lex == 'var' || lex == 'final')) {
      final h = hashString(lex) ^ _kTok;
      _p[0] = h;
      _pTxt = lex;
      _mixPay(0, 1); // L0 only: stripped from L1+
      return;
    }
    if (lex == 'true' || lex == 'false') {
      final h = hashString(lex);
      _p[0] = _p[1] = h;
      _p[2] = _p[3] = _litBool;
      _pTxt = lex;
      _mixPay(0);
      return;
    }
    final h = hashString(lex) ^ _kTok;
    _p[0] = _p[1] = _p[2] = _p[3] = h;
    _pTxt = lex;
    _mixPay(0);
  }

  void _identToken(AstNode n, Token t) {
    final nameId = _intern(t.lexeme);
    final nh = _nameHash[nameId];
    if (n is Declaration) {
      _p[0] = nh;
      _p[1] = _p[2] = _p[3] = _defAbs;
      _pTxt = 'D';
      _mixPay(0);
      return;
    }
    _p[0] = _p[1] = _p[2] = nh;
    _p[3] = _abstractName;
    _pTxt = 'N:${t.lexeme}';
    _mixPay(0);
  }

  void _visitIdent(SimpleIdentifier n) {
    final lex = n.name;
    final nameId = _intern(lex);
    final parent = n.parent;
    final bool isVar;
    if (parent is MethodInvocation && identical(parent.methodName, n)) {
      isVar = parent.target == null && _inScope(nameId);
    } else if (parent is PrefixedIdentifier &&
        identical(parent.identifier, n)) {
      isVar = false;
    } else if (parent is PropertyAccess && identical(parent.propertyName, n)) {
      isVar = false;
    } else if (parent is Label ||
        parent is ConstructorName ||
        parent is ExtensionOverride ||
        (parent is ConstructorFieldInitializer &&
            identical(parent.fieldName, n)) ||
        (parent is SuperConstructorInvocation &&
            identical(parent.constructorName, n)) ||
        (parent is RedirectingConstructorInvocation &&
            identical(parent.constructorName, n))) {
      isVar = false;
    } else {
      isVar =
          _inScope(nameId) || (_looksVar(lex) && !_prefixes.contains(nameId));
    }
    if (!isVar) {
      _leafName(nameId);
      return;
    }
    final local = _inScope(nameId);
    if (_implicitThis && !local && nameId != _thisId) {
      // implicit `this.name` inside an extension member: hash as Prop(this, name)
      _begin(_prop(), 'Prop');
      final cs = _fvTop;
      _leafVar(_thisId, n.offset, true, false);
      _mixChild(cs);
      _p[0] = _p[1] = _p[2] = _p[3] = hashString('.') ^ _kTok;
      _pTxt = '.';
      _mixPay(0);
      final cs2 = _fvTop;
      _leafName(nameId);
      _mixChild(cs2);
      _end(false);
      return;
    }
    _leafVar(nameId, n.offset, local, false);
  }

  int? _propSeed;
  int _prop() => _propSeed ??=
      _kindsById[_kindByName.putIfAbsent('Prop', () {
            final id = _kindsById.length;
            _kindsById.add(_Kind(id, 'Prop', hashString('Prop'), true, false));
            return id;
          })]
          .seed;

  // ---- statement sequences -------------------------------------------------------------

  /// Visits [stmts] (retaining child lists), computes all windows and leaves the
  /// whole-sequence hash + exported free vars as the "child result" mixed into the
  /// current frame.
  void _visitSeqOwner(List<Statement> stmts, AstNode? switchOwner) {
    final dOwner = _depth;
    final cs = _fvTop;
    final m = stmts.length;
    final h8 = Int64List(m * 8);
    final tk = Int32List(m);
    final fs = Int32List(m + 1);
    final canons = opt.debugCanon ? List<String>.filled(m, '') : null;
    for (var k = 0; k < m; k++) {
      fs[k] = _fvTop;
      _visit(stmts[k]);
      for (var q = 0; q < 8; q++) {
        h8[k * 8 + q] = _rH[q];
      }
      tk[k] = _rTok;
      if (canons != null) canons[k] = _rCanon;
    }
    fs[m] = _fvTop;
    final w = opt.window;
    final recIdx = Int32List(m == 0 ? 1 : m * (w + 2))
      ..fillRange(0, m == 0 ? 1 : m * (w + 2), -1);
    var wu = Int32List(64);
    var seqFullLo = Int64List(8);
    var exported = Int32List(0);
    var exportedN = 0;
    var totalTok = 0;
    final accW = Int64List(8);
    var fullIdx = -1;
    final blockIdxPlaceholder = -1;
    // windows
    for (var i = 0; i < m; i++) {
      var wul = 0;
      for (var l = 0; l < kLevels; l++) {
        accW[2 * l] = mixA(kLaneAInit + l, _kSeq);
        accW[2 * l + 1] = mixB(kLaneBInit + l * 7919, _kSeq);
      }
      var tokSum = 0;
      final limit = i == 0 ? m - 1 : (i + w - 1 < m - 1 ? i + w - 1 : m - 1);
      StringBuffer? sbw = opt.debugCanon ? StringBuffer('(SEQ') : null;
      for (var j = i; j <= limit; j++) {
        // fold child j
        for (var l = 0; l < kLevels; l++) {
          accW[2 * l] = mixA(accW[2 * l], h8[j * 8 + 2 * l]);
          accW[2 * l + 1] = mixB(accW[2 * l + 1], h8[j * 8 + 2 * l + 1]);
        }
        sbw?.write(' ${canons![j]}@[');
        for (var r = fs[j]; r < fs[j + 1]; r += 2) {
          final nameId = _fv[r];
          final info = _fv[r + 1];
          var idx = -1;
          for (var q = 0; q < wul; q++) {
            if (wu[2 * q] == nameId) {
              idx = q;
              break;
            }
          }
          fvMergeSteps += wul;
          if (idx < 0) {
            if (2 * wul + 2 > wu.length)
              wu = Int32List(wu.length * 2)..setRange(0, wul * 2, wu);
            idx = wul;
            wu[2 * wul] = nameId;
            wu[2 * wul + 1] = info;
            wul++;
          } else {
            wu[2 * idx + 1] |= info & 3;
          }
          final mm = idx + 1;
          for (var l = 1; l < kLevels; l++) {
            accW[2 * l] = mixA(accW[2 * l], mm);
            accW[2 * l + 1] = mixB(accW[2 * l + 1], mm);
          }
          sbw?.write('$idx,');
        }
        sbw?.write(']');
        tokSum += tk[j];
        final len = j - i + 1;
        final isFull = i == 0 && j == m - 1;
        if (isFull) {
          totalTok = tokSum;
          for (var q = 0; q < 8; q++) {
            seqFullLo[q] = (q & 1) == 0 ? finA(accW[q]) : finB(accW[q]);
          }
        }
        if (len >= 2 && (len <= w || isFull)) {
          // record window
          final hasNext =
              (len + 1 <= w && j + 1 <= limit) ||
              (i == 0 && len + 1 > w && j + 1 == m - 1 && len + 1 >= 2);
          final idx0 = table.length;
          final p2 = i >= 1
              ? ((len + 1) <= w
                    ? recIdx[(i - 1) * (w + 2) + len + 1]
                    : (i == 1 && j == m - 1 ? fullIdx : -1))
              : -1;
          // exported = union minus declared
          var ec = 0;
          for (var q = 0; q < wul; q++) {
            if ((wu[2 * q + 1] & 1) == 0) ec++;
          }
          final fo = tokSum >= opt.fvMinTokens ? table.fvPool.length : -1;
          if (fo >= 0) {
            for (var q = 0; q < wul; q++) {
              if ((wu[2 * q + 1] & 1) == 0) {
                table.fvPool.add(wu[2 * q]);
                table.fvPool.add(wu[2 * q + 1]);
              }
            }
          }
          final node = table.add(
            f: _file,
            s: stmts[i].offset,
            e: stmts[j].end,
            tok: tokSum,
            k: kKindSeq,
            fl: _libFlag,
            fo: fo,
            fc: ec > 255 ? 255 : ec,
            p2: p2,
          );
          assert(node == idx0);
          for (var l = 0; l < kLevels; l++) {
            table.setHash(node, l, finA(accW[2 * l]), finB(accW[2 * l + 1]));
          }
          if (opt.debugCanon) canon.add('${sbw.toString()})');
          if (len <= w) recIdx[i * (w + 2) + len] = node;
          if (isFull) fullIdx = node;
          if (hasNext) {
            table.parent[node] = node + 1;
          } else {
            _pend.add(node);
          }
          // the window (i, j+1) is recorded right after this one only if it also qualifies
        }
      }
      if (i == 0) {
        // export of the whole sequence: union minus declared names
        exported = Int32List(wul * 2);
        for (var q = 0; q < wul; q++) {
          if ((wu[2 * q + 1] & 1) == 0) {
            exported[2 * exportedN] = wu[2 * q];
            exported[2 * exportedN + 1] = wu[2 * q + 1];
            exportedN++;
          }
        }
        if (m == 0) exportedN = 0;
        if (opt.debugCanon) {
          _seqCanon = '${sbw.toString()})';
        }
      }
    }
    if (m == 0) {
      for (var l = 0; l < kLevels; l++) {
        seqFullLo[2 * l] = finA(mixA(kLaneAInit + l, _kSeq));
        seqFullLo[2 * l + 1] = finB(mixB(kLaneBInit + l * 7919, _kSeq));
      }
      if (opt.debugCanon) _seqCanon = '(SEQ)';
    }
    // The pending window records whose parent should be the owner node are in _pend
    // (parent==-1) and get attached when the owner is recorded.
    // Replace retained child lists by the exported list.
    _fvTop = cs;
    _ensureFv(exportedN * 2 + 2);
    for (var q = 0; q < exportedN * 2; q++) {
      _fv[_fvTop + q] = exported[q];
    }
    _fvTop = cs + exportedN * 2;
    for (var q = 0; q < 8; q++) {
      _rH[q] = seqFullLo[q];
    }
    _rTok = totalTok;
    if (opt.debugCanon) _rCanon = _seqCanon;
    assert(dOwner == _depth);
    // mix as a child of the owner frame
    _mixChild(cs);
    // the exported list was merged in place by _mixChild
    if (blockIdxPlaceholder != -1) throw StateError('unreachable');
  }

  String _seqCanon = '';

  // ---- recording -----------------------------------------------------------------------

  void _afterNode(AstNode n, _Kind ki, int d) {
    // registers hold the node result; fv list is [fvBase[d], _fvTop)
    var idx = -1;
    final tok = _rTok;
    if (ki.record && tok >= opt.minRecordTokens) {
      final u0 = _fvBase[d];
      final cnt = (_fvTop - u0) >> 1;
      var fo = -1;
      if (tok >= opt.fvMinTokens) {
        fo = table.fvPool.length;
        for (var q = u0; q < _fvTop; q++) {
          table.fvPool.add(_fv[q]);
        }
      }
      idx = table.add(
        f: _file,
        s: n.offset,
        e: n.end,
        tok: tok,
        k: ki.id,
        fl: _libFlag,
        fo: fo,
        fc: cnt > 255 ? 255 : cnt,
        p2: -1,
      );
      for (var l = 0; l < kLevels; l++) {
        table.setHash(idx, l, _rH[2 * l], _rH[2 * l + 1]);
      }
      if (opt.debugCanon) canon.add(_rCanon);
      for (var q = _pendBase[d]; q < _pend.length; q++) {
        table.parent[_pend[q]] = idx;
      }
      _pend.length = _pendBase[d];
      _pend.add(idx);
    }
    if (opt.fuzzy) _sigStep(d, idx, tok);
  }

  void _sigStep(int d, int idx, int tok) {
    final base = d * 64;
    if (idx >= 0) {
      final h = table.lo(idx, 2);
      if (_sigDirty[d] == 0) {
        for (var i = 0; i < 64; i++) {
          _sigAcc[base + i] = (h * _pa[i] + _pb[i]) >>> 32;
        }
        _sigDirty[d] = 1;
      } else {
        for (var i = 0; i < 64; i++) {
          final v = (h * _pa[i] + _pb[i]) >>> 32;
          if (v < _sigAcc[base + i]) _sigAcc[base + i] = v;
        }
      }
      if (tok >= opt.fuzzyMinTokens) {
        sigOf[idx] = sigPool.length;
        for (var i = 0; i < 64; i++) {
          sigPool.add(_sigAcc[base + i]);
        }
      }
    }
    if (_sigDirty[d] == 1 && d > 0) {
      final pb = (d - 1) * 64;
      if (_sigDirty[d - 1] == 0) {
        for (var i = 0; i < 64; i++) {
          _sigAcc[pb + i] = _sigAcc[base + i];
        }
        _sigDirty[d - 1] = 1;
      } else {
        for (var i = 0; i < 64; i++) {
          if (_sigAcc[base + i] < _sigAcc[pb + i])
            _sigAcc[pb + i] = _sigAcc[base + i];
        }
      }
    }
    _sigDirty[d] = 0;
  }

  void _registerMember(AstNode n) {
    String owner = '';
    List<String> params = const <String>[];
    FunctionBody? body;
    String name;
    var isExt = false;
    var isStatic = false;
    if (n is MethodDeclaration) {
      name = n.name.lexeme;
      body = n.body;
      isStatic = n.isStatic;
      final p = n.parent;
      if (p is ExtensionDeclaration) {
        owner = p.name?.lexeme ?? '<ext>';
        isExt = true;
      } else if (p is NamedCompilationUnitMember) {
        owner = p.name.lexeme;
      }
      params = _paramNames(n.parameters);
    } else {
      n as FunctionDeclaration;
      name = n.name.lexeme;
      body = n.functionExpression.body;
      params = _paramNames(n.functionExpression.parameters);
      isStatic = true;
    }
    int bs = -1, be = -1, rs = -1, re = -1, sc = 0, ss = -1, se = -1;
    var single = false;
    if (body is ExpressionFunctionBody) {
      bs = body.expression.offset;
      be = body.expression.end;
      single = true;
    } else if (body is BlockFunctionBody) {
      bs = body.block.offset;
      be = body.block.end;
      final st = body.block.statements;
      sc = st.length;
      if (sc > 0) {
        ss = st.first.offset;
        se = st.last.end;
      }
      if (sc == 1) {
        final s0 = st.first;
        if (s0 is ReturnStatement && s0.expression != null) {
          rs = s0.expression!.offset;
          re = s0.expression!.end;
        }
      }
    } else {
      return;
    }
    _fileMembers.add(
      UlfMember(
        name: name,
        owner: owner,
        params: params,
        isExtension: isExt,
        isStatic: isStatic,
        file: _file,
        bodyStart: bs,
        bodyEnd: be,
        single: single,
        retStart: rs,
        retEnd: re,
        stmtCount: sc,
        stmtStart: ss,
        stmtEnd: se,
      ),
    );
  }

  List<String> _paramNames(FormalParameterList? l) {
    if (l == null) return const <String>[];
    return <String>[for (final p in l.parameters) p.name?.lexeme ?? '_'];
  }
}
