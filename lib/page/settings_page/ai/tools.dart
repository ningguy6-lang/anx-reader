import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/page/settings_page/ai_privacy.dart';
import 'package:anx_reader/providers/ai_providers.dart';
import 'package:anx_reader/service/ai/tools/ai_tool_registry.dart';
import 'package:anx_reader/widgets/ai/thinking.dart';
import 'package:anx_reader/widgets/ai/tool_approval.dart';
import 'package:anx_reader/widgets/settings/setting_focus.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'surface.dart';

String toolApprovalsLabel(L10n l) =>
    l.chinese ? '默认批准的工具' : 'Default tool approvals';

class AiToolsPane extends ConsumerWidget {
  const AiToolsPane({super.key});

  Widget _approvals(BuildContext context, WidgetRef ref) {
    final prefs = Prefs();
    final l = L10n.of(context);
    final zh = l.chinese;
    final provider = ref
        .read(aiProvidersProvider.notifier)
        .getSelectedProvider();
    final approved = provider == null
        ? 0
        : prefs.approvedChatTools(provider).length;
    return AiGroup(
      children: [
        AiRow(
          toolApprovalsLabel(l),
          key: const ValueKey('settings-tool-approvals'),
          icon: Icons.verified_user_outlined,
          description: provider == null || !provider.canSend
              ? (zh ? '配置对话模型后可授权' : 'Set up a chat model to grant access')
              : (zh
                    ? '${provider.title} · 已批准 $approved 项'
                    : '${provider.title} · $approved approved'),
          onTap: provider == null || !provider.canSend
              ? null
              : () => showToolApproval(
                  context,
                  provider: provider,
                  settings: true,
                  isCurrent: () =>
                      context.mounted &&
                      ref
                              .read(aiProvidersProvider.notifier)
                              .getSelectedProvider() ==
                          provider,
                ),
        ),
        if (prefs.hasToolApprovals)
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: TextButton(
              key: const ValueKey('settings-revoke-tools'),
              onPressed: () async {
                if (!await prefs.clearChatTools() && context.mounted) {
                  ScaffoldMessenger.of(context)
                      .showSnackBar(SnackBar(content: Text(l.commonError)));
                }
              },
              child: Text(
                zh ? '撤销所有模型的默认批准' : 'Revoke defaults for all models',
              ),
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(aiProvidersProvider);
    final prefs = Prefs();
    final l = L10n.of(context);
    final zh = l.chinese;
    final theme = Theme.of(context);
    final groups = [
      zh ? '阅读与选文' : 'Reading',
      zh ? '书库与笔记' : 'Library and notes',
      zh ? '整理书架与标签' : 'Organization and tags',
      zh ? '通用工具' : 'Utilities',
    ];
    int group(String id) => switch (id) {
      'current_reading_metadata' ||
      'current_book_toc' ||
      'current_chapter_content' ||
      'chapter_content_by_href' ||
      'mindmap_draw' => 0,
      'book_content_search' ||
      'bookshelf_lookup' ||
      'notes_search' ||
      'reading_history' => 1,
      'tags_list' ||
      'books_tags_list' ||
      'apply_book_tags' ||
      'bookshelf_organize' => 2,
      _ => 3,
    };
    return ListenableBuilder(
      listenable: prefs,
      builder: (context, _) {
        final enabled = prefs.enabledAiToolIds.toSet();
        Widget row(AiToolDefinition tool) {
          final missing = prefs.aiPrivacy.toolBlocks(tool.id).toList();
          final allowed = missing.isEmpty;
          final selected = enabled.contains(tool.id);
          void change(bool value) {
            if (!prefs.aiPrivacy.allowsTool(tool.id)) return;
            final next = prefs.enabledAiToolIds.toSet();
            if (value) {
              next.add(tool.id);
            } else {
              next.remove(tool.id);
            }
            prefs.enabledAiToolIds = next.toList();
          }

          return AiRow(
            tool.displayName(l),
            key: ValueKey('ai-tool-${tool.id}'),
            description: allowed
                ? tool.description(l)
                : l.toolBlockMessage(missing),
            onTap: allowed
                ? () => change(!selected)
                : () => openAiPrivacy(context, tools: [tool.id]),
            trailing: allowed
                ? Switch.adaptive(value: selected, onChanged: change)
                : Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    child: Icon(
                      Icons.lock_outline_rounded,
                      color: theme.colorScheme.outline,
                      size: 20,
                    ),
                  ),
          );
        }

        return AiPane(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _approvals(context, ref),
              SettingFocus.mark(
                context,
                l.settingsAiTools,
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 12, 4, 4),
                  child: Text(
                    zh ? '点击带锁的工具可直接设置缺少的权限。启用后还需要在聊天中批准，关闭工具会移除已有批准。' : 'Tap a locked tool to review missing permissions. Enabled tools still require approval in chat. Disabling a tool removes its approvals.',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
              for (var i = 0; i < groups.length; i++)
                AiGroup(
                  title: groups[i],
                  inset: 16,
                  children: [
                    for (final tool in AiToolRegistry.definitions)
                      if (group(tool.id) == i) row(tool),
                  ],
                ),
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: TextButton.icon(
                  onPressed: () => prefs.resetEnabledAiTools(),
                  icon: const Icon(Icons.restore_rounded, size: 19),
                  label: Text(zh ? '恢复默认工具开关' : 'Reset enabled tools'),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
