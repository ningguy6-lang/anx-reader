import 'package:anx_reader/enums/ai_reasoning_effort.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/service/ai/model_reasoning.dart';
import 'package:flutter/material.dart';

extension ThinkingLabels on L10n {
  bool get chinese => localeName.startsWith('zh');
  String get thinkingTitle =>
      chinese ? '思考强度' : settingsAiProviderReasoningEffort;
  String get thinkingNote => chinese
      ? '只记住当前模型的选择。强度越高，回答可能越慢，也可能消耗更多 token。'
      : 'Saved for this model. Higher effort can increase latency and token usage.';
  String effortName(AiReasoningEffort level) => switch (level) {
    AiReasoningEffort.auto => settingsAiProviderReasoningEffortAuto,
    AiReasoningEffort.none => chinese ? '关闭' : 'Off',
    AiReasoningEffort.enabled => chinese ? '开启' : 'On',
    AiReasoningEffort.minimal => chinese ? '极低' : 'Minimal',
    AiReasoningEffort.low => settingsAiProviderReasoningEffortLow,
    AiReasoningEffort.medium => settingsAiProviderReasoningEffortMedium,
    AiReasoningEffort.high => settingsAiProviderReasoningEffortHigh,
    AiReasoningEffort.xhigh => chinese ? '超高' : 'Very high',
    AiReasoningEffort.max => chinese ? '最高' : 'Maximum',
  };

  String effortHint(AiReasoningEffort level) => switch (level) {
    AiReasoningEffort.auto => chinese ? '由模型决定' : 'Use the model default',
    AiReasoningEffort.none =>
      chinese ? '直接回答，适合简单问答' : 'Direct answers for simple questions',
    AiReasoningEffort.enabled =>
      chinese ? '启用模型的思考模式' : 'Enable model thinking',
    AiReasoningEffort.minimal => chinese ? '优先响应速度' : 'Prioritize speed',
    AiReasoningEffort.low =>
      chinese ? '快速释义、查词和短句翻译' : 'Definitions and short translations',
    AiReasoningEffort.medium =>
      chinese ? '概括段落、梳理观点' : 'Summaries and explanations',
    AiReasoningEffort.high =>
      chinese ? '分析论证、对照不同观点' : 'Analyze and compare arguments',
    AiReasoningEffort.xhigh =>
      chinese ? '深入推演复杂问题' : 'Work through complex problems',
    AiReasoningEffort.max =>
      chinese ? '最复杂的多步推理，耗时更长' : 'Most demanding tasks, longer wait',
  };
}

class ChatControl extends StatelessWidget {
  const ChatControl({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
    this.selected = false,
    this.expand = false,
  });
  final IconData icon;
  final String label;
  final VoidCallback? onPressed;
  final bool selected, expand;

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    return TextButton(
      style: TextButton.styleFrom(
        foregroundColor: selected ? c.onPrimaryContainer : c.onSurfaceVariant,
        backgroundColor: selected ? c.primaryContainer : c.surfaceContainer,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        minimumSize: const Size(40, 36),
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
        textStyle: Theme.of(context).textTheme.labelMedium
            ?.copyWith(fontWeight: FontWeight.w600),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      onPressed: onPressed,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 17),
          const SizedBox(width: 6),
          Flexible(child: Text(label, overflow: TextOverflow.ellipsis)),
          if (expand) const Icon(Icons.keyboard_arrow_down_rounded, size: 16),
        ],
      ),
    );
  }
}

class ThinkingControl extends StatelessWidget {
  const ThinkingControl({
    super.key,
    required this.model,
    required this.levels,
    required this.selected,
    required this.onChanged,
    this.settings = false,
    this.settingsBuilder,
    this.custom = false,
  });
  final String model;
  final List<AiReasoningEffort> levels;
  final AiReasoningEffort selected;
  final ValueChanged<AiReasoningEffort>? onChanged;
  final bool settings;
  final Widget Function(String value, VoidCallback pick)? settingsBuilder;
  final bool custom;

  @override
  Widget build(BuildContext context) {
    if (levels.isEmpty) return const SizedBox.shrink();
    final l = L10n.of(context);
    final note = !custom
        ? l.thinkingNote
        : l.chinese
        ? '自动时不发送思考参数。手选档位取决于接口支持，强度越高可能越慢、用量越大。'
        : 'Auto omits reasoning options. Other levels depend on the gateway and can increase latency and token use.';
    final current = levels.contains(selected)
        ? selected
        : AiReasoningEffort.auto;
    final c = Theme.of(context).colorScheme;
    Future<void> pick() async {
      final result = await showDialog<AiReasoningEffort>(
        context: context,
        builder: (dialog) => AlertDialog(
          insetPadding: const EdgeInsets.symmetric(
            horizontal: 16,
            vertical: 24,
          ),
          scrollable: true,
          title: Row(
            children: [
              Icon(Icons.psychology_alt_outlined, color: c.primary),
              const SizedBox(width: 10),
              Expanded(child: Text(l.thinkingTitle)),
              IconButton(
                onPressed: () => Navigator.pop(dialog),
                icon: const Icon(Icons.close_rounded),
              ),
            ],
          ),
          content: SizedBox(
            width: 380,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  model,
                  style: Theme.of(context).textTheme.labelLarge
                      ?.copyWith(color: c.primary),
                ),
                const SizedBox(height: 14),
                for (final option in levels)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Material(
                      color: option == current
                          ? c.primaryContainer
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(14),
                      clipBehavior: Clip.antiAlias,
                      child: ListTile(
                        key: ValueKey('effort-${option.code}'),
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 12,
                        ),
                        title: Text(
                          l.effortName(option),
                          style: Theme.of(context).textTheme.titleSmall,
                        ),
                        subtitle: Text(
                          model.startsWith('gemini-2.5-') &&
                                  geminiBudget(option) != null
                              ? '${l.effortHint(option)} · ${geminiBudget(option)} tokens'
                              : l.effortHint(option),
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                        trailing: Icon(
                          option == current
                              ? Icons.check_circle_rounded
                              : Icons.circle_outlined,
                          color: option == current
                              ? c.primary
                              : c.outlineVariant,
                          size: 20,
                        ),
                        onTap: () => Navigator.pop(dialog, option),
                      ),
                    ),
                  ),
                const SizedBox(height: 10),
                Text(
                  note,
                  style: Theme.of(context).textTheme.bodySmall
                      ?.copyWith(color: c.onSurfaceVariant),
                ),
              ],
            ),
          ),
        ),
      );
      if (context.mounted && result != null && result != current) {
        onChanged?.call(result);
      }
    }

    if (settingsBuilder != null && onChanged != null) {
      return settingsBuilder!(l.effortName(current), pick);
    }
    if (settings) {
      return ListTile(
        key: const ValueKey('model-effort-settings'),
        contentPadding: EdgeInsets.zero,
        leading: Icon(Icons.psychology_alt_outlined, color: c.primary),
        title: Text(l.thinkingTitle),
        subtitle: Text(note),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(l.effortName(current), style: TextStyle(color: c.primary)),
            const Icon(Icons.chevron_right_rounded),
          ],
        ),
        onTap: onChanged == null ? null : pick,
      );
    }
    return ChatControl(
      key: const ValueKey('model-effort'),
      icon: Icons.psychology_alt_outlined,
      label: '${l.chinese ? '思考' : l.thinkingTitle} · ${l.effortName(current)}',
      selected:
          current != AiReasoningEffort.auto &&
          current != AiReasoningEffort.none,
      expand: true,
      onPressed: onChanged == null ? null : pick,
    );
  }
}
