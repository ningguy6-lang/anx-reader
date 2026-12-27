import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/enums/ai_chat_display_mode.dart';
import 'package:anx_reader/enums/ai_prompts.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/page/settings_page/ai_privacy.dart';
import 'package:anx_reader/providers/ai_providers.dart';
import 'package:anx_reader/providers/user_prompts.dart';
import 'package:anx_reader/service/ai/tools/ai_tool_registry.dart';
import 'package:anx_reader/widgets/ai/thinking.dart';
import 'package:anx_reader/widgets/common/reader_component_theme.dart';
import 'package:anx_reader/widgets/common/reader_tab_view.dart';
import 'package:anx_reader/widgets/settings/setting_focus.dart';
import 'package:anx_reader_ui/anx_ui.dart' as ui;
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

  /// A direct link from search or chat opens its destination in place so
  /// Back always returns to the original query, task or draft.
  Widget? _target(String label, L10n l) {
    if (label == l.settingsAiTools ||
        label == toolApprovalsLabel(l) ||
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
    if ({
      l.settingsAiRpm,
      l.settingsAiCache,
      l.settingsAiProviderProtocol,
      l.settingsAiProviderReasoningEffort,
      l.settingsAiProviderTestConnection,
      l.settingsAiProviderUrl,
      l.settingsAiProviderApiKeys,
      '阅读统计分析发送提醒',
      advancedAiLabel(l),
    }.contains(label)) {
      return const _AdvancedPane();
    }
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
    return ReaderComponentTheme.ensure(
      context,
      ListenableBuilder(
        listenable: prefs,
        builder: (context, _) {
          final mode = prefs.aiChatDisplayMode;
          final layout = [
            modeLabel(l, mode),
            if (mode != AiChatDisplayMode.popup)
              positionLabel(l, prefs.aiPanelPosition),
            '${prefs.aiChatFontSize.round()} pt',
          ].join(' · ');
          final registry = ref.read(aiProvidersProvider.notifier);
          final current = registry.getSelectedProvider();
          final approvals = current == null
              ? 0
              : prefs.approvedChatTools(current).length;
          final available = prefs.availableAiToolIds.length;
          final tools = [
            zh ? '$available 项可用' : '$available available',
            if (approvals > 0) zh ? '$approvals 项已批准' : '$approvals approved',
          ].join(' · ');
          final prompts = zh ? '提示词' : 'Prompts';
          return AiPane(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                AiModelSettings(registry: registry),
                const SizedBox(height: 8),
                AiGroup(
                  inset: 62,
                  children: [
                    AiSettingLink(
                      key: const ValueKey('ai-display'),
                      glyph: ui.AnxGlyph.split,
                      label: zh ? '对话显示' : l.settingsAiChatDisplay,
                      detail: layout,
                      onTap: () => openAiSection(
                        context,
                        l.settingsAiChatDisplay,
                        const AiDisplayPane(),
                      ),
                    ),
                    AiSettingLink(
                      key: const ValueKey('ai-prompts'),
                      glyph: ui.AnxGlyph.edit,
                      label: prompts,
                      detail: userPrompts.isEmpty
                          ? (zh ? '内置与自定义' : 'Built-in and personal')
                          : (zh
                                ? '内置 · 已启用 $enabled 项自定义提示词'
                                : 'Built-in · $enabled personal enabled'),
                      onTap: () => openAiSection(
                        context,
                        prompts,
                        ReaderTabView(
                          labels: [
                            zh ? '内置提示词' : 'Built-in',
                            zh ? '我的提示词' : 'Personal',
                          ],
                          children: const [
                            AiTemplatesPane(),
                            AiPersonalPromptsPane(),
                          ],
                        ),
                      ),
                    ),
                    AiSettingLink(
                      key: const ValueKey('ai-privacy'),
                      glyph: ui.AnxGlyph.privacy,
                      label: l.privacyTitle,
                      detail: l.privacySummary(prefs.aiPrivacy),
                      onTap: () => openAiPrivacy(context),
                    ),
                    AiSettingLink(
                      key: const ValueKey('ai-manage-tools'),
                      glyph: ui.AnxGlyph.wrench,
                      label: zh ? '工具与授权' : 'Tools and approvals',
                      detail: tools,
                      onTap: () => openAiSection(
                        context,
                        l.settingsAiTools,
                        const AiToolsPane(),
                      ),
                    ),
                    AiSettingLink(
                      key: const ValueKey('ai-advanced'),
                      glyph: ui.AnxGlyph.sliders,
                      label: advancedAiLabel(l),
                      detail: zh
                          ? '接口、思考强度、限流与缓存'
                          : 'Connection, reasoning, limits and cache',
                      onTap: () => openAiSection(
                        context,
                        advancedAiLabel(l),
                        const _AdvancedPane(),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

String advancedAiLabel(L10n l) => l.chinese ? '高级设置' : 'Advanced';

class _AdvancedPane extends StatelessWidget {
  const _AdvancedPane();

  @override
  Widget build(BuildContext context) {
    final prefs = Prefs();
    final l = L10n.of(context);
    return ListenableBuilder(
      listenable: prefs,
      builder: (context, _) => AiPane(
        child: SettingFocus.mark(
          context,
          advancedAiLabel(l),
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const AiConnectionSettings(),
              AiLimitSettings(rpm: prefs.aiRpm, maximum: prefs.maxAiCacheCount),
            ],
          ),
        ),
      ),
    );
  }
}
