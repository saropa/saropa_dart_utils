/// Turns an [AuResult] (cluster of similar code) into a [FunctionProposal]:
/// hole classification, signature (positional / named / optional / defaults /
/// generics / callbacks / records), body, call-site rewrites, parameter budget,
/// cost/benefit score and refusal reasons.  See plans/scanner/dupes/
/// 02_variability.md and 04_one_for_one.md section 4.
library;

import 'dart:math' as math;

import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';

import 'au_types.dart';
import 'facts.dart';
import 'proposal_types.dart';
import 'source.dart';
import 'unifier.dart';

/// Unifies [cluster] and proposes a shared function for it.
FunctionProposal proposeFunction(
  List<AstNodeLike> cluster, {
  ProposalOptions options = const ProposalOptions(),
  ProposalContext context = const ProposalContext(),
  AuOptions au = const AuOptions(),
}) =>
    proposeFromResult(
      unifyMany(cluster, au),
      options: options,
      context: context,
      au: au,
    );

/// Proposes from an existing unification result.
FunctionProposal proposeFromResult(
  AuResult result, {
  ProposalOptions options = const ProposalOptions(),
  ProposalContext context = const ProposalContext(),
  AuOptions au = const AuOptions(),
}) =>
    _Proposer(result, options, context, au).build();

enum _Region { function, statements, expression }

enum _Mode {
  value,
  generic,
  lambda,
  callbackExpr,
  thunk,
  operator,
  flag,
  hook,
  gapCallback,
  trim,
  typeRecv,
}

class _Edit {
  _Edit(this.start, this.end, this.text);
  final int start;
  final int end;
  final String text;
}

class _Col {
  _Col(this.mode, this.holes);
  _Mode mode;
  final List<Hole> holes;
  String name = '';
  String type = 'dynamic';
  String hint = 'value';
  int pos = 0;
  List<int> boundIds = <int>[];
  int arity = 0;
  String? defaultText;
  bool nonConstDefault = false;
  bool nullable = false;
  bool namedParam = false;
  bool required = true;
  bool stmtArg = false;
  bool returns = false;
  String? bound; // generic bound
  String base = '';
  String alt = '';
  List<bool> useAlt = <bool>[];
  String? member; // typeRecv static member
  List<String?> args = <String?>[];
  ParamRole get role => switch (mode) {
        _Mode.value => ParamRole.value,
        _Mode.flag => ParamRole.flag,
        _Mode.hook => ParamRole.hook,
        _Mode.thunk => ParamRole.thunk,
        _ => ParamRole.callback,
      };
}

const Set<String> _stringMethods = <String>{
  'trim',
  'trimLeft',
  'trimRight',
  'toLowerCase',
  'toUpperCase',
  'substring',
  'split',
  'startsWith',
  'endsWith',
  'padLeft',
  'padRight',
  'replaceAll',
  'codeUnitAt',
  'contains',
  'indexOf',
};
const Set<String> _iterMethods = <String>{
  'where',
  'map',
  'any',
  'every',
  'forEach',
  'expand',
  'fold',
  'reduce',
  'firstWhere',
  'lastWhere',
  'singleWhere',
  'takeWhile',
  'skipWhile',
  'toList',
  'toSet',
  'sort',
};
const Map<String, String> _hofNames = <String, String>{
  'map': 'transform',
  'where': 'test',
  'forEach': 'action',
  'any': 'test',
  'every': 'test',
  'expand': 'transform',
  'sort': 'compare',
  'fold': 'combine',
  'reduce': 'combine',
  'firstWhere': 'test',
  'lastWhere': 'test',
  'takeWhile': 'test',
  'skipWhile': 'test',
  'then': 'onValue',
};
const Set<String> _reservedNames = <String>{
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
final RegExp _lowerIdent = RegExp(r'^[a-z_][A-Za-z0-9_]*$');

String _cap(String s) => s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);

class _BinaryFinder extends RecursiveAstVisitor<void> {
  _BinaryFinder(this.opOffset);
  final int opOffset;
  BinaryExpression? found;
  @override
  void visitBinaryExpression(BinaryExpression node) {
    if (node.operator.offset == opOffset) found = node;
    super.visitBinaryExpression(node);
  }
}

class _Proposer {
  _Proposer(this.r, this.o, this.c, this.au)
      : n = r.n,
        p = r.pivotIndex {
    src = sourceOf(r.pivot);
    root = r.pivot;
    region = root is FunctionDeclaration || root is MethodDeclaration
        ? _Region.function
        : root is Block || root is Statement
            ? _Region.statements
            : _Region.expression;
    facts = [for (final x in r.nodes) Facts(x)];
  }

  final AuResult r;
  final ProposalOptions o;
  final ProposalContext c;
  final AuOptions au;
  final int n;
  final int p;
  late final String src;
  late final AstNode root;
  late final _Region region;
  late final List<Facts> facts;
  final List<Refusal> refusals = <Refusal>[];
  final List<String> notes = <String>[];
  final List<_Edit> edits = <_Edit>[];
  final List<_Col> cols = <_Col>[];
  final Set<String> used = <String>{};
  bool _enumCandidate = false;
  Hole? _splitGap;

  HoleBinding pb(Hole h) => h.bindings[p];

  void refuse(RefusalCode code, String msg, [List<int> occ = const <int>[]]) =>
      refusals.add(Refusal(code, msg, occ));

  // ------------------------------------------------------------------ build
  FunctionProposal build() {
    _hazards();
    if (refusals.isNotEmpty) return _refused();
    _classify();
    if (refusals.isNotEmpty) return _refused();
    if (_splitGap != null) return _buildSplit(_splitGap!);
    return _assemble();
  }

  FunctionProposal _refused() => FunctionProposal(
        holes: r.holes,
        refusals: refusals,
        tier: ProposalTier.refused,
        occurrences: n,
        notes: notes,
      );

  // ------------------------------------------------------------------ split
  FunctionProposal _buildSplit(Hole h) {
    final stmts = (root as Block).statements;
    final prefix = stmts.sublist(0, h.blockStart);
    final suffix = stmts.sublist(h.blockEnd);
    final ids = _IdNames()..visitAll(root);
    used
      ..addAll(ids.names)
      ..addAll(_reservedNames);
    final base = _suggestName();
    final prefixText = src.substring(prefix.first.offset, prefix.last.end);
    final suffixText = src.substring(suffix.first.offset, suffix.last.end);
    final gapText = h.bindings.map((b) => b.text).join('\n');
    bool later(String nm) =>
        RegExp('(?<![\\w\$.])${RegExp.escape(nm)}(?![\\w\$])')
            .hasMatch('$gapText\n$suffixText');
    final declaredInPrefix = <String>[];
    for (final s in prefix) {
      for (final d in Facts(s).declared) {
        if (!declaredInPrefix.contains(d)) declaredInPrefix.add(d);
      }
    }
    final outs = declaredInPrefix.where(later).toList();
    List<_Input> inputsOf(List<Statement> ss) {
      final seen = <String>{};
      return [
        for (final id in freeRefs(ss, (_) => false))
          if (seen.add(id.name))
            _Input(
              id.name,
              id.offset,
              declaredTypeOf(id.name, root) ?? _typeFromHook(id) ?? 'dynamic',
            ),
      ];
    }

    final pIn = inputsOf(prefix);
    final sIn = inputsOf(suffix);
    String sigOf(String ret, String nm, List<_Input> ins) =>
        '$ret $nm(${ins.map((x) => '${x.type} ${x.name}').join(', ')})';
    String retOf(List<String> names) {
      if (names.isEmpty) return 'void';
      if (names.length == 1)
        return declaredTypeOf(names.first, root) ?? 'dynamic';
      return '({${names.map((x) => '${declaredTypeOf(x, root) ?? 'dynamic'} $x').join(', ')}})';
    }

    final pName = '${base}Prefix';
    final sName = '${base}Suffix';
    final pRet = retOf(outs);
    var pBody = _dedent(prefixText);
    if (outs.length == 1) {
      pBody = '$pBody\nreturn ${outs.first};';
    } else if (outs.length > 1) {
      pBody = '$pBody\nreturn (${outs.map((x) => '$x: $x').join(', ')});';
    }
    final tailRet = facts[p].returns > 0;
    final sRet = tailRet ? 'dynamic' : 'void';
    final sBody = _dedent(suffixText);
    final pBodyText = '{\n${_indent(pBody)}\n}';
    final sBodyText = '{\n${_indent(sBody)}\n}';
    final pSig = sigOf(pRet, pName, pIn);
    final sSig = sigOf(sRet, sName, sIn);

    final sites = <CallSite>[];
    final off = c.baseOffsets;
    for (var i = 0; i < n; i++) {
      final nb = r.nodes[i] as Block;
      final pc = '$pName(${pIn.map((x) => _nameIn(x.name, i)).join(', ')})';
      final names = [for (final x in outs) _nameIn(x, i)];
      final pStmt = outs.isEmpty
          ? '$pc;'
          : outs.length == 1
              ? 'final ${names.first} = $pc;'
              : 'final (${names.map((x) => ':$x').join(', ')}) = $pc;';
      final sc = '$sName(${sIn.map((x) => _nameIn(x.name, i)).join(', ')})';
      final text = [
        pStmt,
        h.bindings[i].text.trim(),
        tailRet ? 'return $sc;' : '$sc;',
      ].where((s) => s.isNotEmpty).join('\n');
      final b = off == null ? 0 : off[i];
      sites.add(
        CallSite(
          occurrence: i,
          text: text,
          start: nb.statements.first.offset + b,
          end: nb.statements.last.end + b,
        ),
      );
    }
    final loc = locOf(pBody) + locOf(sBody);
    final sc = 3.0 + pIn.length + sIn.length * 0.5;
    final nb = (n - 1) * loc - n * 2.5 - 3 - 3 * sc - 0.1 * n;
    final sim = c.similarity ?? _similarity();
    final score = (nb / (n * math.max(1, loc))).clamp(0.0, 1.0) *
        sim *
        math.sqrt(math.min(n, 6) / 2);
    var tier = nb >= o.minNetBenefit && score >= o.minScore
        ? ProposalTier.suggest
        : score >= o.weakScore
            ? ProposalTier.weak
            : ProposalTier.suppress;
    if (!o.applyCostGate) tier = ProposalTier.suggest;
    notes.add(
      'Split around the variable region: it writes locals used by the '
      'shared suffix, so the middle stays inline at each call site.',
    );
    return FunctionProposal(
      holes: r.holes,
      refusals: refusals,
      tier: tier,
      name: base,
      signature: pSig,
      body: pBodyText,
      returnType: pRet,
      params: [
        for (final x in pIn)
          ParamSpec(
            name: x.name,
            type: x.type,
            role: ParamRole.input,
            named: false,
            isRequired: true,
            args: [for (var i = 0; i < n; i++) _nameIn(x.name, i)],
          ),
      ],
      callSites: sites,
      cost: CostReport(
        signatureComplexity: sc,
        netBenefit: nb,
        score: score,
        bodyLoc: loc,
        similarity: sim,
        risk: 0.1 * n,
      ),
      notes: notes,
      shape: ProposalShape.split,
      parts: [
        FunctionPart(
          role: 'prefix',
          name: pName,
          signature: pSig,
          body: pBodyText,
        ),
        FunctionPart(
          role: 'suffix',
          name: sName,
          signature: sSig,
          body: sBodyText,
        ),
      ],
      occurrences: n,
    );
  }

  // ---------------------------------------------------------------- hazards
  void _hazards() {
    List<int> where(bool Function(Facts) f) => [
          for (var i = 0; i < n; i++)
            if (f(facts[i])) i,
        ];
    bool mixed(bool Function(Facts) f) {
      final k = where(f).length;
      return k != 0 && k != n;
    }

    // sync vs async
    if (region == _Region.function) {
      bool isAsync(AstNode x) => _fbody(x).isAsynchronous;
      bool isGen(AstNode x) => _fbody(x).isGenerator;
      final a = [for (final x in r.nodes) isAsync(x)];
      final g = [for (final x in r.nodes) isGen(x)];
      if (a.toSet().length > 1 && !c.allCallSitesAsync) {
        refuse(
          RefusalCode.asyncMix,
          'sync and async bodies cannot share one function without changing semantics',
        );
      }
      if (g.toSet().length > 1 || (g.first && a.toSet().length > 1)) {
        refuse(
          RefusalCode.streamProtocol,
          'generator / non-generator (Stream vs Future) bodies differ',
        );
      }
    } else {
      if (mixed((f) => f.hasAwait) && !c.allCallSitesAsync) {
        refuse(
          RefusalCode.asyncMix,
          'some occurrences await and others do not',
          where((f) => f.hasAwait),
        );
      }
      if (facts.any((f) => f.hasYield)) {
        refuse(RefusalCode.streamProtocol, 'yield inside the region');
      }
      if (facts.any((f) => f.usesThisSuper)) {
        refuse(
          RefusalCode.thisOrSuper,
          'region uses `this`/`super`; it cannot move to a shared function',
        );
      }
    }
    // try/catch
    if (mixed((f) => f.tries > 0)) {
      refuse(
        RefusalCode.tryPresence,
        'try/catch present in some occurrences and absent in others',
        where((f) => f.tries > 0),
      );
    } else {
      final sets = [
        for (final f in facts)
          (List<String>.of(f.catchTypes)..sort()).join('|'),
      ];
      if (sets.toSet().length > 1) {
        refuse(
          RefusalCode.catchTypeDiffers,
          'catch clauses catch different types',
        );
      }
    }
    // control flow leaving the region
    if (region == _Region.statements) {
      if (facts.any((f) => f.escapes)) {
        refuse(
          RefusalCode.loopEscape,
          'break/continue targets a loop outside the region',
          where((f) => f.escapes),
        );
      }
      final tails = [for (final x in r.nodes) _tailReturns(x)];
      final hasRet = [for (final f in facts) f.returns > 0];
      if (hasRet.toSet().length > 1) {
        refuse(
          RefusalCode.earlyReturnMismatch,
          'one occurrence returns from the enclosing function, others fall through',
          [
            for (var i = 0; i < n; i++)
              if (hasRet[i]) i,
          ],
        );
      } else if (hasRet.first) {
        for (var i = 0; i < n; i++) {
          final nonTail = facts[i].returns - (tails[i] ? 1 : 0);
          if (nonTail > 0) {
            refuse(
              RefusalCode.earlyReturnCrossing,
              'return inside nested control flow crosses the region boundary',
              [i],
            );
            break;
          }
        }
      }
      // assignments to a hole position
      for (final h in r.holes) {
        if (h.slot == 'AssignmentExpression.leftHandSide') {
          refuse(
            RefusalCode.capturedMutation,
            'an assigned variable differs between occurrences (hole ${h.id})',
          );
        }
      }
    }
    // private members across libraries / types
    final privs = [for (final f in facts) f.privateUses];
    if (privs.any((s) => s.isNotEmpty)) {
      final libs = c.libraries;
      final types = [
        for (var i = 0; i < n; i++)
          (c.enclosingTypes != null ? c.enclosingTypes![i] : null) ??
              enclosingTypeName(r.nodes[i]),
      ];
      final differentLib = libs != null && libs.toSet().length > 1;
      final differentType = types.toSet().length > 1;
      final differentNames =
          privs.map((s) => (s.toList()..sort()).join(',')).toSet().length > 1;
      if (differentLib || differentType || differentNames) {
        refuse(
          RefusalCode.privateAccess,
          'private members (${privs.expand((s) => s).toSet().join(', ')}) '
          'are accessed from different libraries/types',
        );
      }
    }
  }

  bool _tailReturns(AstNode x) {
    if (x is Block) {
      return x.statements.isNotEmpty && x.statements.last is ReturnStatement;
    }
    return x is ReturnStatement;
  }

  FunctionBody _fbody(AstNode f) => f is FunctionDeclaration
      ? f.functionExpression.body
      : (f as MethodDeclaration).body;
  FormalParameterList? _plist(AstNode f) => f is FunctionDeclaration
      ? f.functionExpression.parameters
      : (f as MethodDeclaration).parameters;
  TypeAnnotation? _ret(AstNode f) => f is FunctionDeclaration
      ? f.returnType
      : (f as MethodDeclaration).returnType;

  // --------------------------------------------------------------- classify
  Iterable<AstNode> get _regionNodes {
    if (region == _Region.statements && root is Block) {
      return (root as Block).statements;
    }
    return <AstNode>[root];
  }

  (int, int) get _regionRange {
    if (region == _Region.statements && root is Block) {
      final s = (root as Block).statements;
      if (s.isNotEmpty) return (s.first.offset, s.last.end);
      return (root.offset + 1, root.offset + 1);
    }
    return (root.offset, root.end);
  }

  void _classify() {
    final gaps = r.holes
        .where(
          (h) =>
              h.kind == HoleKind.optionalGap ||
              h.kind == HoleKind.statementList,
        )
        .toList();
    for (final g in r.groups) {
      final h = g.first;
      if (h.kind == HoleKind.optionalGap || h.kind == HoleKind.statementList) {
        continue;
      }
      _classifyValueGroup(g);
    }
    if (gaps.isNotEmpty) _classifyGaps(gaps);
    if (refusals.isNotEmpty) return;
    // Holes inside a parameter list (default values) cannot become params.
    for (final h in r.holes) {
      final nd = pb(h).nodes;
      if (nd.isNotEmpty &&
          h.kind != HoleKind.type &&
          nd.first.thisOrAncestorOfType<FormalParameterList>() != null) {
        refuse(
          RefusalCode.unsupportedHole,
          'hole ${h.id} sits inside a parameter list (default value)',
        );
      }
    }
  }

  String? _litType(AstNode? x) {
    if (x is IntegerLiteral) return 'int';
    if (x is DoubleLiteral) return 'double';
    if (x is SimpleStringLiteral) return 'String';
    if (x is BooleanLiteral) return 'bool';
    if (x is NullLiteral) return 'Null';
    if (x is PrefixExpression) return _litType(x.operand);
    return null;
  }

  bool _looksType(String s) =>
      s.isNotEmpty &&
      (s.codeUnitAt(0) >= 65 && s.codeUnitAt(0) <= 90 ||
          const {'int', 'double', 'num', 'bool'}.contains(s));

  void _classifyValueGroup(List<Hole> g) {
    final h = g.first;
    final nd = pb(h).nodes.isEmpty ? null : pb(h).nodes.first;
    final parent = nd?.parent;
    switch (h.kind) {
      case HoleKind.type:
        if (parent is ConstructorName ||
            parent is IsExpression ||
            parent is AsExpression ||
            parent is TypeLiteral) {
          refuse(
            RefusalCode.typeUsedAsValue,
            'a differing type is used in `is`/`as`/constructor position',
          );
          return;
        }
        if (parent is CatchClause) {
          refuse(RefusalCode.catchTypeDiffers, 'catch type differs');
          return;
        }
        final col = _Col(_Mode.generic, g)..pos = pb(h).offset;
        final vals = <String>{
          for (final b in h.bindings) b.normalized.replaceAll(' ', ''),
        };
        col.bound = _lub(vals);
        cols.add(col);
      case HoleKind.operator:
        cols.add(
          _Col(_Mode.operator, g)
            ..pos = pb(h).offset
            ..arity = 2
            ..hint = 'combine',
        );
      case HoleKind.callback:
        if (h.boundVarIds.isNotEmpty) {
          refuse(
            RefusalCode.unsupportedHole,
            'differing lambda (hole ${h.id}) captures variables bound inside the region',
          );
          return;
        }
        final fe = nd as FunctionExpression?;
        cols.add(
          _Col(_Mode.lambda, g)
            ..pos = pb(h).offset
            ..arity = fe?.parameters?.parameters.length ?? 0
            ..hint = _hofHint(parent) ?? 'callback',
        );
      case HoleKind.literal:
        final col = _Col(_Mode.value, g)..pos = pb(h).offset;
        final ts = <String>{
          for (final b in h.bindings) _litType(b.nodes.first) ?? 'dynamic',
        };
        col.nullable = ts.contains('Null');
        ts.remove('Null');
        col.type = ts.isEmpty
            ? 'Object'
            : ts.length == 1
                ? ts.first
                : ts.difference({'int', 'double'}).isEmpty
                    ? 'num'
                    : 'Object';
        col.hint = _argHint(nd) ?? _typeHint(col.type);
        final distinct = {for (final b in h.bindings) b.normalized};
        if (distinct.length >= 3 &&
            n >= 3 &&
            ts.length == 1 &&
            (ts.first == 'String' || ts.first == 'int')) {
          _enumCandidate = true;
          notes.add(
            'Hole ${h.id} has ${distinct.length} distinct constant '
            'values; consider an enum instead of a ${col.type} parameter.',
          );
        }
        cols.add(col);
      case HoleKind.identifier:
      case HoleKind.expression:
        _classifyExprGroup(g, h, nd, parent);
      case HoleKind.statementList:
      case HoleKind.optionalGap:
        break;
    }
  }

  void _classifyExprGroup(List<Hole> g, Hole h, AstNode? nd, AstNode? parent) {
    final pos = pb(h).offset;
    if (h.slot == 'MethodInvocation.methodName') {
      refuse(
        RefusalCode.unsupportedHole,
        'differing method names (hole ${h.id}) need tear-off callbacks, which are not synthesised',
      );
      return;
    }
    // Static receivers: `int.tryParse(s)` vs `double.tryParse(s)`.
    if (h.slot == 'MethodInvocation.target' &&
        parent is MethodInvocation &&
        h.values.every(_looksType)) {
      final inner = r.holes.where(
        (x) =>
            x.id != h.id &&
            pb(x).offset >= parent.offset &&
            pb(x).end <= parent.end,
      );
      if (inner.isNotEmpty) {
        refuse(
          RefusalCode.unsupportedHole,
          'static receiver hole ${h.id} overlaps another hole',
        );
        return;
      }
      cols.add(
        _Col(_Mode.typeRecv, g)
          ..pos = pos
          ..member = parent.methodName.name
          ..arity = parent.argumentList.arguments.length
          ..hint = 'create',
      );
      return;
    }
    final anyLambda = h.bindings.any(
      (b) => b.nodes.first is FunctionExpression,
    );
    // Two-variant wrapper (`cmp` vs `(x, y) => cmp(y, x)`): behaviour flag.
    final distinct =
        <String>{for (final b in h.bindings) b.normalized}.toList();
    if (g.length == 1 &&
        distinct.length == 2 &&
        h.boundVarIds.isEmpty &&
        h.kind == HoleKind.expression &&
        (distinct[0].contains(distinct[1]) ||
            distinct[1].contains(distinct[0]))) {
      final col = _Col(_Mode.flag, g)
        ..pos = pos
        ..type = 'bool';
      final counts = <String, int>{};
      for (final v in h.values) {
        counts[v] = (counts[v] ?? 0) + 1;
      }
      final base =
          counts.entries.reduce((a, b) => b.value > a.value ? b : a).key;
      col.base = [
        for (final b in h.bindings)
          if (b.normalized == base) b.text.trim(),
      ].first;
      final altB = h.bindings.firstWhere((b) => b.normalized != base);
      col.alt = altB.text.trim();
      col.useAlt = [for (final b in h.bindings) b.normalized != base];
      col.hint = _flagName(col.alt);
      cols.add(col);
      return;
    }
    // Higher-order argument (map(f1) vs map(f2)): function-typed parameter.
    final hof = _hofHint(parent);
    if ((hof != null || anyLambda) && h.boundVarIds.isEmpty) {
      cols.add(
        _Col(_Mode.lambda, g)
          ..pos = pos
          ..arity = _arity(h)
          ..hint = hof ?? 'callback',
      );
      return;
    }
    if (h.boundVarIds.isNotEmpty) {
      cols.add(
        _Col(_Mode.callbackExpr, g)
          ..pos = pos
          ..boundIds = h.boundVarIds
          ..arity = h.boundVarIds.length
          ..hint = 'compute',
      );
      return;
    }
    final simple = h.kind == HoleKind.identifier;
    if (!simple && (h.conditional || h.inLoop)) {
      cols.add(
        _Col(_Mode.thunk, g)
          ..pos = pos
          ..hint = 'compute',
      );
      return;
    }
    final col = _Col(_Mode.value, g)..pos = pos;
    col.type = _inferType(h, nd, parent);
    col.hint = _exprHint(h, nd, parent);
    cols.add(col);
  }

  int _arity(Hole h) {
    for (final b in h.bindings) {
      final x = b.nodes.first;
      if (x is FunctionExpression) return x.parameters?.parameters.length ?? 0;
    }
    return 1;
  }

  String? _hofHint(AstNode? parent) {
    if (parent is ArgumentList && parent.parent is MethodInvocation) {
      final m = (parent.parent as MethodInvocation).methodName.name;
      return _hofNames[m];
    }
    return null;
  }

  String? _argHint(AstNode? nd) {
    final parent = nd?.parent;
    if (parent is NamedExpression) {
      final l = parent.name.label.name;
      if (_lowerIdent.hasMatch(l)) return l;
    }
    if (parent is ArgumentList) {
      final gp = parent.parent;
      String? callee;
      if (gp is MethodInvocation) callee = gp.methodName.name;
      if (gp is InstanceCreationExpression) {
        callee = gp.constructorName.type.name2.lexeme;
      }
      if (callee != null) {
        final nm = '${callee[0].toLowerCase()}${callee.substring(1)}Arg';
        if (_lowerIdent.hasMatch(nm)) return nm;
      }
    }
    return null;
  }

  String _typeHint(String t) => switch (t) {
        'int' => 'count',
        'double' => 'factor',
        'num' => 'amount',
        'String' => 'text',
        'bool' => 'flag',
        _ => 'value',
      };

  String _exprHint(Hole h, AstNode? nd, AstNode? parent) {
    final a = _argHint(nd);
    if (a != null && a.endsWith('Arg') == false) return a;
    final v = pb(h).text.trim();
    final last = v.split('.').last;
    if (_lowerIdent.hasMatch(last) && !_reservedNames.contains(last)) {
      return last;
    }
    return a ?? 'value';
  }

  String _flagName(String alt) {
    final m = RegExp(
      r'^\(\s*(\w+)\s*,\s*(\w+)\s*\)\s*=>.*\(\s*\2\s*,\s*\1\s*\)',
    ).firstMatch(alt);
    return m != null ? 'descending' : 'useAlternative';
  }

  String _inferType(Hole h, AstNode? nd, AstNode? parent) {
    if (au.typeOf != null) {
      final ts = <String?>{
        for (final b in h.bindings)
          if (b.nodes.isNotEmpty) au.typeOf!(b.nodes.first),
      };
      if (ts.length == 1 && ts.first != null) return ts.first!;
    }
    if (parent is MethodInvocation && identical(parent.target, nd)) {
      final m = parent.methodName.name;
      if (_stringMethods.contains(m)) return 'String';
      if (_iterMethods.contains(m)) return 'Iterable<dynamic>';
    }
    if (nd is SimpleIdentifier) {
      final t = declaredTypeOf(nd.name, nd);
      if (t != null) return t;
    }
    return 'dynamic';
  }

  String? _lub(Set<String> types) {
    final t = {for (final x in types) x.replaceAll('?', '')};
    if (t.difference({'int', 'double', 'num'}).isEmpty) return 'num';
    final body = fillBody();
    if (body.contains('.compareTo(')) return 'Comparable';
    notes.add(
      'Generic bound for ${types.join('/')} is unconstrained; verify '
      'the body only uses members of Object.',
    );
    return null;
  }

  String fillBody() => r.templateSource;

  // ------------------------------------------------------------------- gaps
  void _classifyGaps(List<Hole> gaps) {
    if (gaps.length > o.maxGaps) {
      refuse(
        RefusalCode.tooManyGaps,
        '${gaps.length} unaligned statement runs (max ${o.maxGaps}): these are different algorithms',
      );
      return;
    }
    // Gap LOC vs shared LOC.
    final shared = locOf(fillWith(const <int, String>{}));
    var gapLoc = 0;
    for (var i = 0; i < n; i++) {
      var l = 0;
      for (final g in gaps) {
        l += locOf(g.bindings[i].text);
      }
      gapLoc = math.max(gapLoc, l);
    }
    if (gapLoc > shared) {
      refuse(
        RefusalCode.gapDominates,
        'unaligned code ($gapLoc LOC) outweighs the shared code ($shared LOC)',
      );
      return;
    }
    for (final h in gaps) {
      final pos = pb(h).offset;
      final binds = h.bindings;
      if (h.boundary == GapBoundary.only && h.inRootBlock) {
        refuse(
          RefusalCode.divergentBranching,
          'no statements are shared between the occurrences',
        );
        return;
      }
      if (h.inRootBlock &&
          (h.boundary == GapBoundary.start || h.boundary == GapBoundary.end)) {
        cols.add(_Col(_Mode.trim, [h])..pos = pos);
        continue;
      }
      final declaredInGap = <String>{};
      final assignedInGap = <String>{};
      for (final b in binds) {
        for (final nd in b.nodes) {
          final f = Facts(nd);
          declaredInGap.addAll(f.declared);
          assignedInGap.addAll(f.assignedSimple);
        }
      }
      final afterGap = h.inRootBlock && root is Block
          ? (root as Block)
              .statements
              .skip(h.blockEnd)
              .map((s) => src.substring(s.offset, s.end))
              .join('\n')
          : '';
      final writes = [
        ...declaredInGap,
        ...assignedInGap,
      ].any((nm) => RegExp('(?<![\\w\$.])$nm(?![\\w\$])').hasMatch(afterGap));
      if (h.kind == HoleKind.optionalGap) {
        cols.add(
          _Col(_Mode.hook, [h])
            ..pos = pos
            ..boundIds = h.boundVarIds
            ..arity = h.boundVarIds.length
            ..required = false,
        );
        continue;
      }
      if (writes && h.inRootBlock && gaps.length == 1 && cols.isEmpty) {
        _splitGap = h;
        return;
      }
      final cb = _Col(_Mode.gapCallback, [h])
        ..pos = pos
        ..boundIds = h.boundVarIds
        ..arity = h.boundVarIds.length
        ..stmtArg = true;
      final inCatch = _inCatch(
        pb(h).nodes.isNotEmpty ? pb(h).nodes.first : null,
      );
      cb.hint = inCatch ? 'onError' : 'compute';
      final rets = [
        for (final b in binds)
          if (b.present) b.nodes.any((x) => Facts(x).returns > 0),
      ];
      if (rets.toSet().length > 1) {
        refuse(
          RefusalCode.earlyReturnMismatch,
          'only some variants of the differing block return',
        );
        return;
      }
      cb.returns = rets.isNotEmpty && rets.first;
      cols.add(cb);
    }
  }

  bool _inCatch(AstNode? x) {
    var q = x?.parent;
    while (q != null) {
      if (q is CatchClause) return true;
      q = q.parent;
    }
    return false;
  }

  String fillWith(Map<int, String> m) => r.fill(m);

  // --------------------------------------------------------------- assemble
  String _nameIn(String pivotName, int i) {
    for (final b in r.boundVars) {
      if (b.names[p] == pivotName) return b.names[i];
    }
    return pivotName;
  }

  FunctionProposal _assemble() {
    // seed used names with every identifier in the pivot
    final ids = _IdNames(
      (off) => r.holes.any((h) => off >= pb(h).offset && off < pb(h).end),
    )..visitAll(root);
    used
      ..addAll(ids.names)
      ..addAll(_reservedNames);
    final name = _suggestName();
    used.add(name);

    // ---- free inputs (statements / expressions) ----
    final inputs = <_Input>[];
    if (region != _Region.function) {
      final holeRanges = <(int, int)>[
        for (final h in r.holes) (pb(h).offset, pb(h).end),
      ];
      bool excluded(int off) =>
          holeRanges.any((x) => off >= x.$1 && off < x.$2);
      for (final id in freeRefs(_regionNodes, excluded)) {
        // names bound by a lambda parameter etc. are not inputs
        if (r.boundVars.any((b) => b.names[p] == id.name)) continue;
        inputs.add(
          _Input(
            id.name,
            id.offset,
            declaredTypeOf(id.name, id) ?? _typeFromHook(id) ?? 'dynamic',
          ),
        );
      }
    }

    // ---- name the columns ----
    cols.sort((a, b) => a.pos.compareTo(b.pos));
    var genericIdx = 0;
    final generics = <GenericParam>[];
    final genericName = <_Col, String>{};
    for (final col in cols) {
      var base = col.hint;
      if (col.mode == _Mode.generic) {
        final gn = genericIdx == 0 ? 'T' : String.fromCharCode(84 + genericIdx);
        genericIdx++;
        genericName[col] = gn;
        generics.add(GenericParam(gn, col.bound));
        continue;
      }
      if (col.mode == _Mode.hook) {
        base = _hookName(col.holes.first);
      } else if (col.mode == _Mode.typeRecv) {
        base = 'create';
      }
      if (!_lowerIdent.hasMatch(base) || _reservedNames.contains(base)) {
        base = _typeHint(col.type);
      }
      var nm = base;
      var k = 2;
      while (used.contains(nm)) {
        nm = '$base$k';
        k++;
      }
      used.add(nm);
      col.name = nm;
    }

    // ---- types and arguments ----
    for (final col in cols) {
      _finishColumn(col, genericName[col]);
    }
    // ---- build edits (after defaults are known) ----
    edits.clear();
    for (final col in cols) {
      for (final h in col.holes) {
        _addEdits(col, h, genericName[col]);
      }
    }

    // ---- budget on callbacks/flags/generics ----
    final nCallbacks = cols
        .where(
          (x) =>
              x.role == ParamRole.callback ||
              x.role == ParamRole.thunk ||
              x.role == ParamRole.hook,
        )
        .length;
    final nFlags = cols.where((x) => x.mode == _Mode.flag).length;
    if (nFlags > o.maxFlags) {
      refuse(
        RefusalCode.flagBudget,
        '$nFlags behaviour flags (max ${o.maxFlags}): flag explosion',
      );
    }
    if (nCallbacks > o.maxCallbacks) {
      refuse(
        RefusalCode.callbackBudget,
        '$nCallbacks callbacks (max ${o.maxCallbacks})',
      );
    }
    if (generics.length > o.maxGenerics) {
      refuse(
        RefusalCode.genericBudget,
        '${generics.length} generic type parameters (max ${o.maxGenerics})',
      );
    }

    // ---- outputs ----
    final outputs = _outputs();
    if (outputs.length > o.maxOutputs) {
      refuse(
        RefusalCode.outputBudget,
        '${outputs.length} values escape the region (max ${o.maxOutputs})',
      );
    }
    if (region == _Region.statements) {
      // mutated non-local targets that differ are holes; same-target mutation ok
      for (var i = 0; i < n; i++) {
        final bad = facts[i].assignedSimple.where(
              (x) =>
                  !facts[i].declared.contains(x) &&
                  !outputs.contains(_pivotName(x, i)),
            );
        if (bad.isNotEmpty && c.afterText == null) {
          // treated as outputs already; nothing to do
        }
      }
    }

    // ---- parameters ----
    final all = <_P>[];
    for (final col in cols) {
      if (col.mode == _Mode.generic || col.mode == _Mode.trim) continue;
      all.add(_P(col.pos, col: col));
    }
    for (final inp in inputs) {
      all.add(_P(inp.pos, input: inp));
    }
    all.sort((a, b) => a.pos.compareTo(b.pos));

    // original parameters (function kind)
    final origPositional = <FormalParameter>[];
    final origOptPositional = <FormalParameter>[];
    final origNamed = <FormalParameter>[];
    if (region == _Region.function) {
      final pl = _plist(root);
      if (pl != null) {
        for (final fp in pl.parameters) {
          if (fp.isNamed) {
            origNamed.add(fp);
          } else if (fp.isOptionalPositional) {
            origOptPositional.add(fp);
          } else {
            origPositional.add(fp);
          }
        }
      }
    }
    final origCount =
        origPositional.length + origOptPositional.length + origNamed.length;
    final newCount = all.length;
    if (origCount + newCount > o.maxParams) {
      refuse(
        RefusalCode.paramBudget,
        '${origCount + newCount} parameters (max ${o.maxParams})',
      );
    }
    if (refusals.isNotEmpty) return _refused();

    // positional vs named
    final newTypes = [
      for (final x in all) x.col != null ? x.col!.type : x.input!.type,
    ];
    final anyOptional = all.any(
      (x) => x.col != null && (!x.col!.required || x.col!.mode == _Mode.flag),
    );
    final distinct = newTypes.where((t) => t != 'dynamic').toSet().length ==
        newTypes.where((t) => t != 'dynamic').length;
    final dynCount = newTypes.where((t) => t == 'dynamic').length;
    final canPositional = origOptPositional.isEmpty &&
        origNamed.isEmpty &&
        origCount + newCount <= 2 &&
        !anyOptional &&
        distinct &&
        dynCount <= 1;
    final specs = <ParamSpec>[];
    for (final x in all) {
      final col = x.col;
      if (col != null) {
        col.namedParam = !canPositional || !col.required;
        specs.add(
          ParamSpec(
            name: col.name,
            type: col.type,
            role: col.role,
            named: col.namedParam,
            isRequired: col.required,
            defaultValue: col.defaultText != null && !col.nonConstDefault
                ? col.defaultText
                : (col.mode == _Mode.flag ? 'false' : null),
            holeIds: [for (final h in col.holes) h.id],
            args: col.args,
          ),
        );
      } else {
        final inp = x.input!;
        specs.add(
          ParamSpec(
            name: inp.name,
            type: inp.type,
            role: ParamRole.input,
            named: !canPositional,
            isRequired: true,
            args: [for (var i = 0; i < n; i++) _nameIn(inp.name, i)],
          ),
        );
      }
    }

    // ---- text ----
    return _compose(
      name,
      specs,
      generics,
      genericName,
      outputs,
      origPositional,
      origOptPositional,
      origNamed,
    );
  }

  String? _typeFromHook(SimpleIdentifier id) => au.typeOf?.call(id);

  String _pivotName(String occName, int i) {
    for (final b in r.boundVars) {
      if (b.names[i] == occName) return b.names[p];
    }
    return occName;
  }

  String _hookName(Hole h) {
    for (final b in h.bindings) {
      for (final nd in b.nodes) {
        final f = Facts(nd);
        for (final s in f.strings) {
          final w = RegExp(r'[A-Za-z]+').firstMatch(s)?.group(0);
          if (w != null && w.length > 1) return 'on${_cap(w.toLowerCase())}';
        }
        if (f.calls.isNotEmpty) return 'on${_cap(f.calls.first)}';
      }
    }
    return 'onHook';
  }

  List<String> _outputs() {
    if (region != _Region.statements) return const <String>[];
    final out = <String>[];
    final f = facts[p];
    final after = c.afterText;
    bool usedAfter(String nm) => after == null
        ? false
        : RegExp('(?<![\\w\$.])$nm(?![\\w\$])').hasMatch(after[p]);
    for (final a in f.assignedSimple) {
      if (f.declared.contains(a)) continue;
      if (after == null || usedAfter(a)) out.add(a);
    }
    if (after != null) {
      for (final d in f.declared) {
        if (usedAfter(d) && !out.contains(d)) out.add(d);
      }
    }
    return out;
  }

  String _suggestName() {
    if (c.name != null) return c.name!;
    if (region == _Region.function) {
      final names = <String>{
        for (final x in r.nodes)
          x is FunctionDeclaration
              ? x.name.lexeme
              : (x as MethodDeclaration).name.lexeme,
      };
      if (names.length == 1) return names.first;
      final ws = [for (final nm in names) _words(nm)];
      final common = <String>[];
      for (var i = 0; i < ws.first.length; i++) {
        final w = ws.first[i];
        if (ws.every((x) => x.length > i && x[i] == w)) {
          common.add(w);
        } else {
          break;
        }
      }
      if (common.isNotEmpty) return 'shared${_cap(common.join())}';
    }
    final calls = facts[p].calls;
    final picked = <String>[];
    for (final cl in calls) {
      if (!picked.contains(cl) && _lowerIdent.hasMatch(cl)) picked.add(cl);
      if (picked.length == 2) break;
    }
    if (picked.isNotEmpty) return 'shared${picked.map(_cap).join()}';
    return 'sharedBlock';
  }

  List<String> _words(String name) => RegExp(r'[A-Z]?[a-z0-9]+|[A-Z]+(?![a-z])')
      .allMatches(name)
      .map((m) => m.group(0)!)
      .toList();

  // ------------------------------------------------------ edits / arguments
  void _addEdits(_Col col, Hole h, String? gname) {
    final b = pb(h);
    switch (col.mode) {
      case _Mode.value:
        final rep = col.nonConstDefault
            ? '(${col.name} ?? ${col.defaultText})'
            : col.name;
        edits.add(_Edit(b.offset, b.end, rep));
      case _Mode.generic:
        edits.add(_Edit(b.offset, b.end, gname!));
      case _Mode.lambda:
        edits.add(_Edit(b.offset, b.end, col.name));
      case _Mode.thunk:
        edits.add(_Edit(b.offset, b.end, '${col.name}()'));
      case _Mode.callbackExpr:
        final a = [for (final id in col.boundIds) r.boundVars[id].names[p]];
        edits.add(_Edit(b.offset, b.end, '${col.name}(${a.join(', ')})'));
      case _Mode.flag:
        edits.add(
          _Edit(b.offset, b.end, '(${col.name} ? ${col.alt} : ${col.base})'),
        );
      case _Mode.operator:
        final f = _BinaryFinder(b.offset);
        root.accept(f);
        final be = f.found;
        if (be != null) {
          edits.add(
            _Edit(
              be.offset,
              be.end,
              '${col.name}(${src.substring(be.leftOperand.offset, be.leftOperand.end)}, '
              '${src.substring(be.rightOperand.offset, be.rightOperand.end)})',
            ),
          );
        }
      case _Mode.typeRecv:
        final inv = pb(h).nodes.first.parent as MethodInvocation;
        final args = inv.argumentList.arguments
            .map((a) => src.substring(a.offset, a.end))
            .join(', ');
        edits.add(_Edit(inv.offset, inv.end, '${col.name}($args)'));
      case _Mode.hook:
        final a = [for (final id in col.boundIds) r.boundVars[id].names[p]];
        edits.add(
          _Edit(b.offset, b.end, '${col.name}?.call(${a.join(', ')});'),
        );
      case _Mode.gapCallback:
        final a = [for (final id in col.boundIds) r.boundVars[id].names[p]];
        edits.add(
          _Edit(
            b.offset,
            b.end,
            '${col.returns ? 'return ' : ''}${col.name}(${a.join(', ')});',
          ),
        );
      case _Mode.trim:
        edits.add(_Edit(b.offset, b.end, ''));
    }
  }

  void _finishColumn(_Col col, String? gname) {
    final h = col.holes.first;
    switch (col.mode) {
      case _Mode.generic:
        col.args = [for (final b in h.bindings) b.text.trim()];
        return;
      case _Mode.value:
        final vals = [for (final b in h.bindings) b.text.trim()];
        col.args = vals;
        // default = mode when share >= 0.5 and count >= 2
        final counts = <String, int>{};
        for (final v in vals) {
          counts[v] = (counts[v] ?? 0) + 1;
        }
        var best = vals.first;
        for (final v in vals) {
          if (counts[v]! > counts[best]!) best = v;
        }
        if (counts[best]! >= 2 && counts[best]! / n >= 0.5) {
          col.defaultText = best;
          col.required = false;
          col.nonConstDefault = !_isConstLike(best);
          col.args = [for (final v in vals) v == best ? null : v];
        }
        if (vals.contains('null')) col.nullable = true;
        if (col.nullable || col.nonConstDefault) {
          if (col.type != 'dynamic' && !col.type.endsWith('?')) {
            col.type = '${col.type}?';
          }
          if (col.nonConstDefault) col.required = false;
        }
      case _Mode.lambda:
        col.args = [for (final b in h.bindings) b.text.trim()];
        col.type =
            'dynamic Function(${List.filled(col.arity, 'dynamic').join(', ')})';
        if (col.holes.length > 1 && col.holes.any((x) => x.slot == 'x')) {}
      case _Mode.operator:
        col.args = [for (final b in h.bindings) '(a, b) => a ${b.text} b'];
        col.type = 'dynamic Function(dynamic, dynamic)';
      case _Mode.typeRecv:
        col.args = [for (final b in h.bindings) '${b.text}.${col.member}'];
        col.type =
            'dynamic Function(${List.filled(col.arity, 'dynamic').join(', ')})';
      case _Mode.thunk:
        col.args = [for (final b in h.bindings) '() => ${b.text.trim()}'];
        col.type = 'dynamic Function()';
      case _Mode.callbackExpr:
        col.args = [
          for (final b in h.bindings)
            '(${[
              for (final id in col.boundIds) r.boundVars[id].names[b.occurrence]
            ].join(', ')}) => ${b.text.trim()}',
        ];
        col.type =
            'dynamic Function(${List.filled(col.arity, 'dynamic').join(', ')})';
      case _Mode.flag:
        col.args = [for (var i = 0; i < n; i++) col.useAlt[i] ? 'true' : null];
        col.required = false;
        col.defaultText = 'false';
      case _Mode.hook:
        col.required = false;
        col.args = [
          for (final b in h.bindings)
            b.present
                ? '(${[
                    for (final id in col.boundIds)
                      r.boundVars[id].names[b.occurrence]
                  ].join(', ')}) {\n${b.text.trim()}\n}'
                : null,
        ];
        col.type =
            'void Function(${List.filled(col.arity, 'dynamic').join(', ')})?';
      case _Mode.gapCallback:
        col.args = [
          for (final b in h.bindings)
            '(${[
              for (final id in col.boundIds) r.boundVars[id].names[b.occurrence]
            ].join(', ')}) {\n${b.text.trim()}\n}',
        ];
        col.type =
            '${col.returns ? 'dynamic' : 'void'} Function(${List.filled(col.arity, 'dynamic').join(', ')})';
      case _Mode.trim:
        col.args = [
          for (final b in h.bindings) b.present ? b.text.trim() : null,
        ];
    }
  }

  bool _isConstLike(String t) => RegExp(
        r'''^(-?\d[\d_.eE+-]*|'[^'$]*'|"[^"$]*"|true|false|null|const\s.*|[A-Z]\w*\.\w+)$''',
      ).hasMatch(t);

  // ------------------------------------------------------------------- text
  String _slice(int start, int end) {
    var t = src.substring(start, end);
    final es = edits.where((e) => e.start >= start && e.end <= end).toList()
      ..sort(
        (a, b) => b.start != a.start
            ? b.start.compareTo(a.start)
            : b.end.compareTo(a.end),
      );
    for (final e in es) {
      t = t.replaceRange(e.start - start, e.end - start, e.text);
    }
    return t;
  }

  String _dedent(String t) {
    final lines = t.split('\n');
    if (lines.length == 1) return t.trim();
    var minIndent = 1 << 30;
    for (var i = 1; i < lines.length; i++) {
      if (lines[i].trim().isEmpty) continue;
      final ind = lines[i].length - lines[i].trimLeft().length;
      if (ind < minIndent) minIndent = ind;
    }
    if (minIndent == 1 << 30) minIndent = 0;
    final out = <String>[lines.first.trim()];
    for (var i = 1; i < lines.length; i++) {
      if (lines[i].trim().isEmpty) continue;
      out.add(
        lines[i].length >= minIndent
            ? lines[i].substring(minIndent)
            : lines[i].trimLeft(),
      );
    }
    return out.where((l) => l.trim().isNotEmpty).join('\n');
  }

  String _indent(String t, [String pad = '  ']) =>
      t.split('\n').map((l) => l.isEmpty ? l : '$pad$l').join('\n');

  FunctionProposal _compose(
    String name,
    List<ParamSpec> specs,
    List<GenericParam> generics,
    Map<_Col, String> genericName,
    List<String> outputs,
    List<FormalParameter> origPositional,
    List<FormalParameter> origOptPositional,
    List<FormalParameter> origNamed,
  ) {
    final allAwait =
        region != _Region.function && facts.every((f) => f.hasAwait);
    final isAsync =
        region == _Region.function ? _fbody(root).isAsynchronous : allAwait;
    final tailRet = region == _Region.statements && facts[p].returns > 0;

    String ret;
    String body;
    final gen = generics.isEmpty
        ? ''
        : '<${generics.map((g) => g.text.replaceAll('Comparable', 'Comparable<${g.name}>')).join(', ')}>';

    String paramList(
      List<String> extraPositional,
      List<String> origPos,
      List<String> origOpt,
      List<String> origNamedTxt,
    ) {
      final pos = [...origPos, ...extraPositional];
      final named = [
        ...origNamedTxt,
        for (final s in specs)
          if (s.named) s.declaration,
      ];
      final parts = <String>[...pos];
      if (origOpt.isNotEmpty) parts.add('[${origOpt.join(', ')}]');
      if (named.isNotEmpty) parts.add('{${named.join(', ')}}');
      return parts.join(', ');
    }

    final newPositional = [
      for (final s in specs)
        if (!s.named) s.declaration,
    ];

    if (region == _Region.function) {
      String fp(FormalParameter fp) => _slice(fp.offset, fp.end);
      final retNode = _ret(root);
      ret = retNode == null ? '' : _slice(retNode.offset, retNode.end);
      final b = _fbody(root);
      body = _slice(b.offset, b.end).trim();
      final plist = paramList(
        newPositional,
        origPositional.map(fp).toList(),
        origOptPositional.map(fp).toList(),
        origNamed.map(fp).toList(),
      );
      final sig = '${ret.isEmpty ? '' : '$ret '}$name$gen($plist)';
      return _finish(
        name,
        sig,
        body,
        ret.isEmpty ? 'dynamic' : ret,
        isAsync,
        specs,
        generics,
        outputs,
        tailRet,
      );
    }

    final (rs, re) = _regionRange;
    var core = _dedent(_slice(rs, re));
    if (region == _Region.expression) {
      ret = 'dynamic';
      if (au.typeOf != null) {
        final t = au.typeOf!(root);
        if (t != null) ret = t;
      }
      if (isAsync) ret = 'Future<$ret>';
      final plist = paramList(newPositional, const [], const [], const []);
      final sig = '$ret $name$gen($plist)';
      final b = '${isAsync ? 'async ' : ''}=> $core;';
      return _finish(
        name,
        sig,
        b,
        ret,
        isAsync,
        specs,
        generics,
        outputs,
        false,
      );
    }
    // statements
    String inner = core;
    var retType = 'void';
    if (tailRet) {
      retType = 'dynamic';
    } else if (outputs.length == 1) {
      retType = declaredTypeOf(outputs.first, root) ?? 'dynamic';
      inner = '$inner\nreturn ${outputs.first};';
    } else if (outputs.length > 1) {
      final fields = [
        for (final x in outputs) '${declaredTypeOf(x, root) ?? 'dynamic'} $x',
      ];
      retType = '({${fields.join(', ')}})';
      inner = '$inner\nreturn (${outputs.map((x) => '$x: $x').join(', ')});';
    }
    if (isAsync) retType = 'Future<${retType == 'void' ? 'void' : retType}>';
    final plist = paramList(newPositional, const [], const [], const []);
    final sig = '$retType $name$gen($plist)';
    final b = '${isAsync ? 'async ' : ''}{\n${_indent(inner)}\n}';
    return _finish(
      name,
      sig,
      b,
      retType,
      isAsync,
      specs,
      generics,
      outputs,
      tailRet,
    );
  }

  FunctionProposal _finish(
    String name,
    String signature,
    String body,
    String returnType,
    bool isAsync,
    List<ParamSpec> specs,
    List<GenericParam> generics,
    List<String> outputs,
    bool tailRet,
  ) {
    // ---- call sites ----
    final sites = <CallSite>[];
    final base = c.baseOffsets;
    for (var i = 0; i < n; i++) {
      final args = <String>[];
      // original function parameters first
      if (region == _Region.function) {
        final pl = _plist(r.nodes[i]);
        if (pl != null) {
          for (final fp in pl.parameters) {
            final inner = fp is DefaultFormalParameter ? fp.parameter : fp;
            final nm = inner.name?.lexeme;
            if (nm == null) continue;
            if (fp.isNamed) {
              args.add('$nm: $nm');
            } else {
              args.add(nm);
            }
          }
        }
      }
      final positional = [
        for (final s in specs)
          if (!s.named && s.args[i] != null) s.args[i]!,
      ];
      final named = [
        for (final s in specs)
          if (s.named && s.args[i] != null) '${s.name}: ${s.args[i]}',
      ];
      final origPos = args.where((a) => !a.contains(': ')).toList();
      final origNamed = args.where((a) => a.contains(': ')).toList();
      final call = '$name(${[
        ...origPos,
        ...positional,
        ...origNamed,
        ...named
      ].join(', ')})';
      String text;
      int start, end;
      final nodeI = r.nodes[i];
      switch (region) {
        case _Region.function:
          final b = _fbody(nodeI);
          start = b.offset;
          end = b.end;
          text = '${b.isAsynchronous ? 'async ' : ''}=> $call;';
        case _Region.expression:
          start = nodeI.offset;
          end = nodeI.end;
          text = isAsync ? '(await $call)' : call;
        case _Region.statements:
          if (nodeI is Block && nodeI.statements.isNotEmpty) {
            start = nodeI.statements.first.offset;
            end = nodeI.statements.last.end;
          } else {
            start = nodeI.offset;
            end = nodeI.end;
          }
          text = _stmtCall(call, i, isAsync, tailRet, outputs);
          // trimmed extras stay outside the call
          final before = StringBuffer();
          final after = StringBuffer();
          for (final col in cols) {
            if (col.mode != _Mode.trim) continue;
            final h = col.holes.first;
            final bd = h.bindings[i];
            if (!bd.present) continue;
            (h.boundary == GapBoundary.start ? before : after).writeln(
              bd.text.trim(),
            );
          }
          text = '${before.toString()}$text\n${after.toString()}'.trim();
      }
      final off = base == null ? 0 : base[i];
      sites.add(
        CallSite(occurrence: i, text: text, start: start + off, end: end + off),
      );
    }

    // ---- extension form ----
    final ext = _extensionForm(name, signature, body, specs, generics);

    // ---- cost ----
    final bodyLoc = locOf(body);
    final nValue = specs
        .where((s) => s.role == ParamRole.value || s.role == ParamRole.input)
        .length;
    final nOpt = specs
        .where(
          (s) =>
              !s.isRequired &&
              s.role != ParamRole.flag &&
              s.role != ParamRole.hook,
        )
        .length;
    final nNamed = specs.where((s) => s.named).length;
    final nCb = specs
        .where((s) => s.role == ParamRole.callback || s.role == ParamRole.hook)
        .length;
    final nFlag = specs.where((s) => s.role == ParamRole.flag).length;
    final nThunk = specs.where((s) => s.role == ParamRole.thunk).length;
    final sc = 1.0 * nValue +
        1.5 * nOpt +
        0.5 * nNamed +
        2.5 * nCb +
        3.0 * nFlag +
        2.0 * generics.length +
        2.0 * math.max(0, outputs.length - 1) +
        (isAsync && region != _Region.function ? 1.5 : 0) +
        4.0 * nThunk;
    var callCost = 0.0;
    for (var i = 0; i < n; i++) {
      final explicit = specs
          .where((s) => s.args[i] != null && s.role != ParamRole.input)
          .length;
      callCost += 1 + 0.5 * explicit;
    }
    final hazards = outputs.length + (isAsync ? 1 : 0) + nThunk;
    final risk = 2.0 * hazards + 0.1 * n;
    final nb = (n - 1) * bodyLoc - callCost - 3 - 3 * sc - risk;
    final sim = c.similarity ?? _similarity();
    final score = (nb / (n * math.max(1, bodyLoc))).clamp(0.0, 1.0) *
        sim *
        math.sqrt(math.min(n, 6) / 2);

    if (o.applyCostGate) {
      if (sc > 0.6 * (n - 1) * bodyLoc) {
        refuse(
          RefusalCode.costGate,
          'signature complexity $sc exceeds 60% of the saved lines',
        );
      } else if (bodyLoc < 4 && specs.length > 2) {
        refuse(
          RefusalCode.costGate,
          'body under 4 LOC with more than 2 parameters',
        );
      } else {
        // lambda arguments heavier than the body
        var heavy = true;
        var anyArg = false;
        for (var i = 0; i < n; i++) {
          var lam = 0, other = 0;
          for (final s in specs) {
            final a = s.args[i];
            if (a == null) continue;
            anyArg = true;
            if (s.role == ParamRole.callback || s.role == ParamRole.hook) {
              lam += a.length;
            } else {
              other += a.length;
            }
          }
          if (other > 0 || lam <= body.length) heavy = false;
        }
        if (anyArg && heavy) {
          refuse(
            RefusalCode.costGate,
            'call-site lambdas are larger than the shared body',
          );
        }
      }
    }
    final cost = CostReport(
      signatureComplexity: sc,
      netBenefit: nb,
      score: score,
      bodyLoc: bodyLoc,
      similarity: sim,
      risk: risk,
    );
    ProposalTier tier;
    if (refusals.isNotEmpty) {
      tier = ProposalTier.refused;
    } else if (!o.applyCostGate) {
      tier = ProposalTier.suggest;
    } else if (nb >= o.minNetBenefit && score >= o.minScore) {
      tier = ProposalTier.suggest;
    } else if (score >= o.weakScore) {
      tier = ProposalTier.weak;
    } else {
      tier = ProposalTier.suppress;
    }
    return FunctionProposal(
      holes: r.holes,
      refusals: refusals,
      tier: tier,
      name: name,
      signature: signature,
      body: body,
      returnType: returnType,
      isAsync: isAsync,
      params: specs,
      generics: generics,
      outputs: outputs.length > 1 ? outputs : const <String>[],
      callSites: sites,
      extensionForm: ext,
      cost: cost,
      notes: notes,
      enumCandidate: _enumCandidate,
      occurrences: n,
    );
  }

  String _stmtCall(
    String call,
    int i,
    bool isAsync,
    bool tailRet,
    List<String> outputs,
  ) {
    final c0 = isAsync ? 'await $call' : call;
    if (tailRet) return 'return $c0;';
    if (outputs.isEmpty) return '$c0;';
    final names = [for (final x in outputs) _nameIn(x, i)];
    final declared = [
      for (final x in outputs) facts[i].declared.contains(_nameIn(x, i)),
    ];
    if (outputs.length == 1) {
      return declared.first
          ? 'final ${names.first} = $c0;'
          : '${names.first} = $c0;';
    }
    if (declared.every((d) => d)) {
      return 'final (${outputs.indexed.map((e) => ':${names[e.$1]}').join(', ')}) = $c0;';
    }
    final b = StringBuffer('final \$r = $c0;');
    for (var k = 0; k < outputs.length; k++) {
      b.write(
        '\n${declared[k] ? 'final ' : ''}${names[k]} = \$r.${outputs[k]};',
      );
    }
    return b.toString();
  }

  double _similarity() {
    final total = normText(r.pivot).split(' ').length;
    var inHoles = 0;
    for (final h in r.holes) {
      inHoles += math.max(
        1,
        pb(h).normalized.isEmpty ? 0 : pb(h).normalized.split(' ').length,
      );
    }
    return math.max(0.0, 1.0 - inHoles / math.max(1, total));
  }

  String _extensionForm(
    String name,
    String signature,
    String body,
    List<ParamSpec> specs,
    List<GenericParam> generics,
  ) {
    if (region == _Region.function || specs.isEmpty) return '';
    final first = specs.first;
    if (first.named ||
        first.role != ParamRole.input && first.role != ParamRole.value) {
      return '';
    }
    final t = first.type.replaceAll('?', '');
    const recv = <String>{'String', 'int', 'double', 'num', 'bool'};
    final baseT = t.split('<').first;
    if (!recv.contains(baseT) &&
        !t.startsWith('List<') &&
        !t.startsWith('Iterable<')) {
      return '';
    }
    final rest = specs.skip(1).map((s) => s.declaration).toList();
    final posRest = [
      for (final s in specs.skip(1))
        if (!s.named) s.declaration,
    ];
    final namedRest = [
      for (final s in specs.skip(1))
        if (s.named) s.declaration,
    ];
    final plist = [
      ...posRest,
      if (namedRest.isNotEmpty) '{${namedRest.join(', ')}}',
    ].join(', ');
    final head = signature.substring(
      0,
      signature.contains(' $name') ? signature.indexOf(' $name') : 0,
    );
    final b = body.replaceAllMapped(
      RegExp('(?<![\\w\$.])${RegExp.escape(first.name)}(?![\\w\$])'),
      (_) => 'this',
    );
    rest.clear();
    return 'extension ${_cap(name)}On${_cap(baseT)} on $t {\n'
        '  $head $name($plist) $b\n}';
  }
}

class _Input {
  _Input(this.name, this.pos, this.type);
  final String name;
  final int pos;
  final String type;
}

class _P {
  _P(this.pos, {this.col, this.input});
  final int pos;
  final _Col? col;
  final _Input? input;
}

class _IdNames extends RecursiveAstVisitor<void> {
  _IdNames([this.excluded]);
  final bool Function(int offset)? excluded;
  final Set<String> names = <String>{};
  void visitAll(AstNode n) => n.accept(this);
  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    if (excluded == null || !excluded!(node.offset)) names.add(node.name);
    super.visitSimpleIdentifier(node);
  }

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    names.add(node.name.lexeme);
    super.visitVariableDeclaration(node);
  }

  @override
  void visitSimpleFormalParameter(SimpleFormalParameter node) {
    final nm = node.name;
    if (nm != null) names.add(nm.lexeme);
    super.visitSimpleFormalParameter(node);
  }
}
