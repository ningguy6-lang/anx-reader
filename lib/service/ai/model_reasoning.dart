import 'package:anx_reader/enums/ai_reasoning_effort.dart';
import 'package:anx_reader/models/ai_provider.dart';
import 'package:anx_reader/service/ai/hosted_search.dart' show SearchApi;

typedef _E = AiReasoningEffort;
const _standard = [_E.auto, _E.low, _E.medium, _E.high];
const _toggle = [_E.auto, _E.none, _E.enabled];

/// Capabilities are keyed by endpoint and actual model, never by display name.
/// An empty list means that no user override is known to be supported.
List<AiReasoningEffort> reasoningLevels(SearchApi? api, String name) {
  final model = name.trim();
  if (model.isEmpty) return const [];
  switch (api) {
    case SearchApi.deepSeek:
      if (const {
        'deepseek-flash',
        'deepseek-v4-flash',
        'deepseek-v4-pro',
      }.contains(model)) {
        return const [_E.auto, _E.none, _E.low, _E.high, _E.max];
      }
    case SearchApi.openAI:
      final id = model.replaceFirst(RegExp(r'-\d{4}-\d{2}-\d{2}$'), '');
      if (RegExp(r'^gpt-5\.(2|4|5)(-mini|-nano)?$').hasMatch(id)) {
        return const [_E.auto, _E.none, _E.low, _E.medium, _E.high, _E.xhigh];
      }
      if (id == 'gpt-5.1') {
        return const [_E.auto, _E.none, _E.low, _E.medium, _E.high];
      }
      if (const {
        'gpt-5',
        'gpt-5-mini',
        'gpt-5-nano',
        'o1',
        'o3',
        'o3-mini',
        'o4-mini',
      }.contains(id)) {
        return _standard;
      }
      if (id == 'gpt-6.3-astra') return const [..._standard, _E.xhigh];
    case SearchApi.claude:
      if (RegExp(r'^claude-(opus|sonnet)-4-6(-\d{8})?$').hasMatch(model)) {
        return const [..._standard, _E.max];
      }
      if (RegExp(r'^claude-(opus|sonnet|haiku)-(4-[7-9]|5(-\d)?)(-\d{8})?$')
          .hasMatch(model)) {
        return const [..._standard, _E.xhigh, _E.max];
      }
    case SearchApi.gemini:
      if (RegExp(r'^gemini-2\.5-(pro|flash(-lite)?)(-\d{3})?$')
          .hasMatch(model)) {
        return model.contains('pro')
            ? _standard
            : const [_E.auto, _E.none, _E.low, _E.medium, _E.high];
      }
      if (RegExp(r'^gemini-3(\.[158])?-flash(-lite)?(-preview.*)?$')
              .hasMatch(model) &&
          !model.contains('image')) {
        return const [_E.auto, _E.minimal, _E.low, _E.medium, _E.high];
      }
      if (model.startsWith('gemini-3-pro')) {
        return const [_E.auto, _E.low, _E.high];
      }
      if (model.startsWith('gemini-3.1-pro') || model == 'gemini-4-carbon') {
        return _standard;
      }
      if (model == 'gemini-4-neon') return const [..._standard, _E.xhigh];
    case SearchApi.dashScope || SearchApi.ark:
      if (api!.canThink(model)) return _toggle;
    default:
      break;
  }
  return const [];
}

// Hosted search requires a known server. Reasoning on a custom gateway
// only needs the wire protocol selected by its owner. Unknown model aliases
// can opt in, but "auto" must never add fields to a compatibility request.
typedef ReasoningOptions = ({SearchApi? api, List<AiReasoningEffort> levels});

ReasoningOptions reasoningOptions({
  required SearchApi? identified,
  required AiProtocol protocol,
  required bool custom,
  required String model,
}) {
  final native = reasoningLevels(identified, model);
  if (!custom ||
      model.trim().isEmpty ||
      native.isNotEmpty ||
      protocol == AiProtocol.gemini) {
    return (api: identified, levels: native);
  }
  final api = protocol == AiProtocol.claude
      ? SearchApi.claude
      : SearchApi.openAI;
  final known = reasoningLevels(api, model);
  return (
    api: api,
    levels: known.isNotEmpty
        ? known
        : api == SearchApi.claude
        ? const [..._standard, _E.xhigh, _E.max]
        : const [
            _E.auto,
            _E.none,
            _E.minimal,
            _E.low,
            _E.medium,
            _E.high,
            _E.xhigh,
            _E.max,
          ],
  );
}

extension ModelReasoning on AiProvider {
  ReasoningOptions get _reasoning => reasoningOptions(
    identified: SearchApi.identify(url, protocol),
    protocol: protocol,
    custom: isCustomAiProfile(id),
    model: model,
  );
  List<AiReasoningEffort> get levels => _reasoning.levels;
  AiReasoningEffort get effort =>
      levels.contains(reasoningEffort) ? reasoningEffort : _E.auto;

  Map<String, String> get savedEfforts => {
    ...modelEfforts,
    if (model.trim().isNotEmpty && effort != _E.auto) model.trim(): effort.code,
  };

  AiProvider chooseEffort(AiReasoningEffort value) {
    if (!levels.contains(value)) throw ArgumentError.value(value);
    final saved = savedEfforts;
    if (value == _E.auto) {
      saved.remove(model.trim());
    } else {
      saved[model.trim()] = value.code;
    }
    return copyWith(reasoningEffort: value, modelEfforts: saved);
  }

  AiProvider chooseModel(String name) {
    final saved = savedEfforts;
    final next = copyWith(
      model: name.trim(),
      modelEfforts: saved,
      reasoningEffort: _E.fromCode(saved[name.trim()]),
    );
    return next.copyWith(reasoningEffort: next.effort);
  }

  /// Called on the immutable recipient immediately before dispatch. Preserve
  /// all SDK-provided tools, generation settings and message serialization.
  void applyReasoning(Map<String, dynamic> body, {bool hosted = false}) {
    final level = effort;
    if (level == _E.auto) return;
    final enabled = level != _E.none;
    switch (_reasoning.api) {
      case SearchApi.deepSeek:
        body['thinking'] = {'type': enabled ? 'enabled' : 'disabled'};
        if (enabled) body['reasoning_effort'] = level.code;
      case SearchApi.openAI:
        if (hosted || protocol == AiProtocol.responses) {
          body['reasoning'] = {'effort': level.code};
        } else {
          body['reasoning_effort'] = level.code;
        }
      case SearchApi.claude:
        body['thinking'] = {'type': 'adaptive'};
        body['output_config'] = {
          ...?body['output_config'] as Map?,
          'effort': level.code,
        };
      case SearchApi.gemini:
        body['generationConfig'] = {
          ...?body['generationConfig'] as Map?,
          'thinkingConfig': model.trim().startsWith('gemini-2.5-')
              ? {'thinkingBudget': geminiBudget(level)}
              : {'thinkingLevel': level.code},
        };
      case SearchApi.ark:
        body['thinking'] = {'type': enabled ? 'enabled' : 'disabled'};
      case SearchApi.dashScope:
        body['enable_thinking'] = enabled;
      default:
        break;
    }
  }
}

int? geminiBudget(AiReasoningEffort level) => switch (level) {
  _E.none => 0,
  _E.low => 1024,
  _E.medium => 4096,
  _E.high => 8192,
  _ => null,
};
