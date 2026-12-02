/// Data model of a function proposal derived from an [AuResult].
library;

import 'au_types.dart';

/// Why a cluster must NOT be turned into a shared function (data, not prose).
enum RefusalCode {
  asyncMix,
  streamProtocol,
  divergentBranching,
  earlyReturnMismatch,
  earlyReturnCrossing,
  loopEscape,
  privateAccess,
  tryPresence,
  catchTypeDiffers,
  capturedMutation,
  paramBudget,
  callbackBudget,
  flagBudget,
  genericBudget,
  outputBudget,
  tooManyGaps,
  gapDominates,
  typeUsedAsValue,
  unsupportedHole,
  thisOrSuper,
  costGate,
}

class Refusal {
  const Refusal(this.code, this.message, [this.occurrences = const <int>[]]);
  final RefusalCode code;
  final String message;
  final List<int> occurrences;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'code': code.name,
        'message': message,
        if (occurrences.isNotEmpty) 'occurrences': occurrences,
      };
}

/// How a parameter is used.
enum ParamRole { value, callback, thunk, flag, hook, input }

class GenericParam {
  const GenericParam(this.name, this.bound);
  final String name;
  final String? bound;
  String get text => bound == null ? name : '$name extends $bound';
}

/// One parameter of the proposed function.
class ParamSpec {
  ParamSpec({
    required this.name,
    required this.type,
    required this.role,
    required this.named,
    required this.isRequired,
    this.defaultValue,
    this.holeIds = const <int>[],
    this.args = const <String?>[],
  });

  String name;
  String type;
  final ParamRole role;
  bool named;
  bool isRequired;

  /// Source text of the default; null when there is none.
  final String? defaultValue;
  final List<int> holeIds;

  /// Per occurrence argument text; null = omitted (default / hook absent).
  final List<String?> args;

  bool get isOptional => !isRequired;

  /// Declaration text inside the parameter list.
  String get declaration {
    final d = defaultValue != null ? ' = $defaultValue' : '';
    if (named) return '${isRequired ? 'required ' : ''}$type $name$d';
    return '$type $name';
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'name': name,
        'type': type,
        'role': role.name,
        'isNamed': named,
        'isRequired': isRequired,
        if (defaultValue != null) 'defaultValue': defaultValue,
        'holes': holeIds,
        'values': [for (final a in args) a],
      };
}

class CallSite {
  const CallSite({
    required this.occurrence,
    required this.text,
    required this.start,
    required this.end,
  });

  final int occurrence;

  /// Replacement text for `[start, end)` of that occurrence's source.
  final String text;
  final int start;
  final int end;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'occurrence': occurrence,
        'text': text,
        'start': start,
        'end': end,
      };
}

enum ProposalTier { suggest, weak, suppress, refused }

class CostReport {
  const CostReport({
    required this.signatureComplexity,
    required this.netBenefit,
    required this.score,
    required this.bodyLoc,
    required this.similarity,
    required this.risk,
  });

  final double signatureComplexity;
  final double netBenefit;
  final double score;
  final int bodyLoc;
  final double similarity;
  final double risk;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'signatureComplexity': signatureComplexity,
        'netBenefit': netBenefit,
        'score': score,
        'bodyLoc': bodyLoc,
        'similarity': similarity,
        'risk': risk,
      };
}

/// A helper function when the proposal is a split around a variable region.
class FunctionPart {
  const FunctionPart({
    required this.role,
    required this.name,
    required this.signature,
    required this.body,
  });
  final String role;
  final String name;
  final String signature;
  final String body;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'role': role,
        'name': name,
        'signature': signature,
        'body': body,
      };
}

/// Strategy used for gaps and branches.
enum ProposalShape { function, split }

/// A proposed shared function / extension method for a cluster.
class FunctionProposal {
  FunctionProposal({
    required this.holes,
    required this.refusals,
    required this.tier,
    this.name = '',
    this.signature = '',
    this.body = '',
    this.returnType = 'void',
    this.isAsync = false,
    this.params = const <ParamSpec>[],
    this.generics = const <GenericParam>[],
    this.outputs = const <String>[],
    this.callSites = const <CallSite>[],
    this.extensionForm = '',
    this.cost,
    this.notes = const <String>[],
    this.shape = ProposalShape.function,
    this.parts = const <FunctionPart>[],
    this.enumCandidate = false,
    this.occurrences = 0,
  });

  /// Hole table of the underlying unification.
  final List<Hole> holes;
  final List<Refusal> refusals;
  final ProposalTier tier;
  final String name;
  final String signature;
  final String body;
  final String returnType;
  final bool isAsync;
  final List<ParamSpec> params;
  final List<GenericParam> generics;

  /// Output variable names when the region produces several values (record).
  final List<String> outputs;
  final List<CallSite> callSites;
  final String extensionForm;
  final CostReport? cost;
  final List<String> notes;
  final ProposalShape shape;
  final List<FunctionPart> parts;

  /// A hole has >= 3 distinct constant values: consider an enum.
  final bool enumCandidate;
  final int occurrences;

  bool get isRefused => refusals.isNotEmpty;
  bool get accepted => tier == ProposalTier.suggest;
  int get callbackCount => params
      .where(
        (p) =>
            p.role == ParamRole.callback ||
            p.role == ParamRole.thunk ||
            p.role == ParamRole.hook,
      )
      .length;

  String get fullText => '$signature $body'.trim();

  Map<String, dynamic> toJson() => <String, dynamic>{
        'tier': tier.name,
        'accepted': accepted,
        'name': name,
        'signature': signature,
        'body': body,
        'returnType': returnType,
        'isAsync': isAsync,
        'shape': shape.name,
        'params': [for (final p in params) p.toJson()],
        'generics': [for (final g in generics) g.text],
        if (outputs.isNotEmpty) 'outputs': outputs,
        'callSites': [for (final c in callSites) c.toJson()],
        'extensionForm': extensionForm,
        'refusals': [for (final r in refusals) r.toJson()],
        if (cost != null) 'cost': cost!.toJson(),
        'notes': notes,
        if (parts.isNotEmpty) 'parts': [for (final p in parts) p.toJson()],
        if (enumCandidate) 'enumCandidate': true,
        'holes': [for (final h in holes) h.toJson()],
      };
}

/// Knobs (plans/scanner/dupes/02_variability.md Section 9/11).
class ProposalOptions {
  const ProposalOptions({
    this.maxParams = 4,
    this.maxCallbacks = 2,
    this.maxFlags = 1,
    this.maxGenerics = 1,
    this.maxOutputs = 2,
    this.minNetBenefit = 6,
    this.minScore = 0.35,
    this.weakScore = 0.2,
    this.applyCostGate = true,
    this.maxGaps = 2,
  });

  final int maxParams;
  final int maxCallbacks;
  final int maxFlags;
  final int maxGenerics;
  final int maxOutputs;
  final double minNetBenefit;
  final double minScore;
  final double weakScore;

  /// When false the cost model still scores but never refuses or demotes
  /// (structure-only use, e.g. library matching).
  final bool applyCostGate;
  final int maxGaps;
}

/// Per-input facts the AST alone cannot supply.
class ProposalContext {
  const ProposalContext({
    this.name,
    this.libraries,
    this.enclosingTypes,
    this.afterText,
    this.baseOffsets,
    this.similarity,
    this.allCallSitesAsync = false,
  });

  /// Forces the function name.
  final String? name;

  /// Library identity (file path) per occurrence; used for private access.
  final List<String>? libraries;

  /// Enclosing class name per occurrence when the node has no real parent chain.
  final List<String?>? enclosingTypes;

  /// Source text following each region within its enclosing scope; used to
  /// find outputs (locals read after the region).
  final List<String>? afterText;

  /// Added to binding/call-site offsets to obtain file coordinates.
  final List<int>? baseOffsets;
  final double? similarity;

  /// All call sites are already in async context (sync/async mix tolerated).
  final bool allCallSitesAsync;
}
