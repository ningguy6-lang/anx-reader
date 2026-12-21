import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/enums/ai_chat_display_mode.dart';
import 'package:anx_reader/enums/ai_prompts.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/providers/ai_providers.dart';
import 'package:anx_reader/providers/user_prompts.dart';
import 'package:anx_reader/service/ai/tools/ai_tool_registry.dart';
import 'package:anx_reader/widgets/ai/thinking.dart';
import 'package:anx_reader/widgets/settings/setting_focus.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'ai/display.dart';
import 'ai/limits.dart';
import 'ai/models.dart';
import 'ai/prompts.dart';
import 'ai/surface.dart';
import 'ai/tools.dart';

Future<void> openDefaultImageSettings(BuildContext context) {
  final l = L10n.of(context);
  return openAiSection(
    context,
    l.settingsAi,
    SettingFocus(label: l.aiDefaultImageModel, child: const AISettings()),
  );
}

class AISettings extends ConsumerWidget {
  const AISettings({super.key});

  /// Search and the chat composer can open an individual tool or template.
  /// Render the right pane directly so Back goes to the original entry point.
  Widget? _target(String label, L10n l) {
    if (label == l.settingsAiTools ||
        AiToolRegistry.definitions.any(
          (tool) => tool.displayName(l) == label,
        )) {
      return const AiToolsPane();
    }
    if (label == l.settingsAiPrompt ||
        label == '阅读统计分析' ||
        AiPrompts.values.any((id) => promptLabel(l, id) == label)) {
      return const AiTemplatesPane();
    }
    if (label == l.settingsAiUserPrompts) return const AiPersonalPromptsPane();
    if (label == l.settingsAiChatDisplay) return const AiDisplayPane();
    return null;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = L10n.of(context);
    final zh = l.chinese;
    final focus = SettingFocus.of(context);
    if (focus != null) {
      final pane = _target(focus, l);
      if (pane != null) return pane;
    }
    ref.watch(aiProvidersProvider);
    final userPrompts = ref.watch(userPromptsProvider);
    final enabled = userPrompts.where((p) => p.enabled).length;
    final prefs = Prefs();
    return ListenableBuilder(
      listenable: prefs,
      builder: (context, _) {
        final mode = prefs.aiChatDisplayMode;
        final layout = [
          modeLabel(l, mode),
          if (mode != AiChatDisplayMode.popup)
            positionLabel(l, prefs.aiPanelPosition),
          '${prefs.aiChatFontSize.round()} pt',
        ].join(' · ');
        final reading = AiGroup(
          title: zh ? '阅读与提示词' : 'Reading and prompts',
          children: [
            AiRow(
              l.settingsAiChatDisplay,
              key: const ValueKey('ai-display'),
              icon: Icons.view_sidebar_outlined,
              description: layout,
              onTap: () => openAiSection(
                context,
                l.settingsAiChatDisplay,
                const AiDisplayPane(),
              ),
            ),
            AiRow(
              zh ? '内置提示词' : 'Built-in prompts',
              key: const ValueKey('ai-templates'),
              icon: Icons.article_outlined,
              description: zh
                  ? '摘要、翻译、思维导图与阅读分析'
                  : 'Summaries, translations, mind maps and analysis',
              onTap: () => openAiSection(
                context,
                l.settingsAiPrompt,
                const AiTemplatesPane(),
              ),
            ),
            AiRow(
              l.settingsAiUserPrompts,
              key: const ValueKey('ai-personal-prompts'),
              icon: Icons.bolt_rounded,
              description: userPrompts.isEmpty
                  ? (zh ? '添加常用的快捷任务' : 'Add your own shortcuts')
                  : (zh ? '已启用 $enabled 项' : '$enabled enabled'),
              onTap: () => openAiSection(
                context,
                l.settingsAiUserPrompts,
                const AiPersonalPromptsPane(),
              ),
            ),
          ],
        );
        final access = AiPermissionSettings(
          chat: ref.read(aiProvidersProvider.notifier).getSelectedProvider(),
        );
        return AiPane(
          maxWidth: 940,
          child: LayoutBuilder(
            builder: (context, size) {
              final wide =
                  size.maxWidth >= 680 &&
                  MediaQuery.textScalerOf(context).scale(14) < 18;
              Widget column(List<Widget> children) => Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: children,
              );
              final limits = AiLimitSettings(
                rpm: prefs.aiRpm,
                maximum: prefs.maxAiCacheCount,
              );
              if (!wide) {
                return column([
                  const AiModelSettings(),
                  reading,
                  access,
                  limits,
                ]);
              }
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    flex: 11,
                    child: column([const AiModelSettings(), reading]),
                  ),
                  const SizedBox(width: 20),
                  Expanded(flex: 10, child: column([access, limits])),
                ],
              );
            },
          ),
        );
      },
    );
  }
}
