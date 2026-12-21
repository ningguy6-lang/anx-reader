import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/models/ai_provider.dart';
import 'package:anx_reader/page/settings_page/ai_privacy.dart';
import 'package:anx_reader/providers/ai_chat.dart';
import 'package:anx_reader/service/ai/tools/ai_tool_registry.dart';
import 'package:anx_reader/widgets/ai/thinking.dart';
import 'package:flutter/material.dart';

typedef ToolChoice = ({bool once, List<String> ids});

Future<ToolChoice?> showToolApproval(
  BuildContext context, {
  required AiProvider provider,
  required bool Function() isCurrent,
  List<String>? once,
  bool settings = false,
}) async {
  final prefs = Prefs();
  final choices = (once ?? prefs.approvedChatTools(provider))
      .where(prefs.availableAiToolIds.contains)
      .toSet();
  final l = L10n.of(context);
  final zh = l.chinese;
  final result = await showDialog<ToolChoice>(
    context: context,
    builder: (dialog) => StatefulBuilder(
      builder: (context, update) {
        final saved = prefs.approvedChatTools(provider);
        final allowed = prefs.availableAiToolIds;
        final enabled = prefs.enabledAiToolIds.toSet();

        Future<void> review(String id) async {
          // Keep the dialog and its unsaved choices. Visiting privacy never
          // selects an unlocked tool or submits the chat draft.
          await openAiPrivacy(context, tools: [id]);
          if (!context.mounted) return;
          final remaining = prefs.approvedChatTools(provider);
          update(() {
            choices.retainAll(prefs.availableAiToolIds);
            choices.removeAll(saved.where((id) => !remaining.contains(id)));
          });
        }

        void finish({bool once = false, bool revoke = false}) {
          Navigator.pop<ToolChoice>(dialog, (
            once: once,
            ids: revoke ? <String>[] : allowed.where(choices.contains).toList(),
          ));
        }

        return AlertDialog(
          insetPadding: const EdgeInsets.symmetric(
            horizontal: 16,
            vertical: 20,
          ),
          scrollable: true,
          title: Text(zh ? '工具授权' : 'Tool permissions'),
          content: SizedBox(
            width: 440,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  ChatDelivery(provider, selection: false).recipient,
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                const SizedBox(height: 8),
                Text(
                  zh
                      ? '默认批准后，此模型在以后的普通聊天中可以直接使用所选工具。工具可能跨书读取正文、笔记或阅读记录，并将结果发送给该服务。'
                      : 'Default approvals apply to future regular chats with this model. Selected tools may read text, notes or history across books and send results to this service.',
                ),
                if (saved.isNotEmpty)
                  TextButton.icon(
                    key: const ValueKey('tools-revoke'),
                    onPressed: () => finish(revoke: true),
                    icon: const Icon(Icons.undo),
                    label: Text(zh ? '撤销默认批准' : 'Revoke defaults'),
                  ),
                if (enabled.isEmpty)
                  Text(
                    zh
                        ? '请先在 AI 设置中启用工具'
                        : 'Enable tools in AI settings first.',
                  ),
                if (allowed.isNotEmpty)
                  Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 4,
                    children: [
                      Text(
                        zh
                            ? '已选 ${choices.length} 项'
                            : '${choices.length} selected',
                      ),
                      TextButton(
                        onPressed: () => update(() => choices.addAll(allowed)),
                        child: Text(zh ? '全选可用' : 'All available'),
                      ),
                      TextButton(
                        onPressed: () => update(choices.clear),
                        child: Text(zh ? '清空' : 'None'),
                      ),
                    ],
                  ),
                for (final def in AiToolRegistry.definitions.where(
                  (d) => enabled.contains(d.id),
                ))
                  if (!allowed.contains(def.id))
                    ListTile(
                      key: ValueKey('tool-locked-${def.id}'),
                      contentPadding: EdgeInsets.zero,
                      title: Text(def.displayName(l)),
                      subtitle: Text(
                        l.toolBlockMessage(prefs.aiPrivacy.toolBlocks(def.id)),
                      ),
                      trailing: const Icon(
                        Icons.lock_outline_rounded,
                        size: 20,
                      ),
                      onTap: () => review(def.id),
                    )
                  else
                    CheckboxListTile(
                      key: ValueKey('tool-${def.id}'),
                      contentPadding: EdgeInsets.zero,
                      title: Text(def.displayName(l)),
                      subtitle: Text(def.description(l)),
                      value: choices.contains(def.id),
                      onChanged: (v) => update(() {
                        if (v == true) {
                          choices.add(def.id);
                        } else {
                          choices.remove(def.id);
                        }
                      }),
                    ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: Text(l.commonCancel),
            ),
            if (!settings)
              TextButton(
                key: const ValueKey('tools-once'),
                onPressed: () => finish(once: true),
                child: Text(
                  choices.isEmpty
                      ? (zh ? '本次不用' : 'Skip once')
                      : (zh ? '仅本次' : 'Just once'),
                ),
              ),
            FilledButton(
              key: const ValueKey('tools-default'),
              onPressed: choices.isEmpty ? null : () => finish(),
              child: Text(zh ? '默认批准' : 'Set default'),
            ),
          ],
        );
      },
    ),
  );
  if (!context.mounted || !isCurrent()) return null;
  if (result == null) return null;
  if (!result.once && !await prefs.saveChatTools(provider, result.ids)) {
    if (context.mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(l.commonError)));
    }
    return null;
  }
  return result;
}
