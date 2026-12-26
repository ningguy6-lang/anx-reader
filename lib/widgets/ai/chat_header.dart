part of 'ai_chat_stream.dart';

enum _ChatMenu { history, newChat, font, settings }

class _ChatHeader extends StatelessWidget implements PreferredSizeWidget {
  const _ChatHeader({
    required this.provider,
    required this.busy,
    required this.trailing,
    required this.onMenu,
    required this.onConnection,
    required this.compact,
  });
  final AiProvider? provider;
  final bool busy, compact;
  final List<Widget> trailing;
  final ValueChanged<_ChatMenu> onMenu;
  final VoidCallback onConnection;

  @override
  Size get preferredSize => Size.fromHeight(compact ? 44 : 56);

  @override
  Widget build(BuildContext context) {
    final l = L10n.of(context);
    final theme = Theme.of(context);
    final title = provider?.model.trim() ?? '';
    final newChat = l.aiNewChat;
    return AppBar(
      automaticallyImplyLeading: false,
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      toolbarHeight: preferredSize.height,
      titleSpacing: 4,
      centerTitle: false,
      leadingWidth: 44,
      leading: compact
          ? null
          : IconButton(
              tooltip: l.history,
              icon: const ui.AnxLineIcon(ui.AnxGlyph.clock),
              onPressed: () => onMenu(_ChatMenu.history),
            ),
      title: Tooltip(
        message: l.chinese ? '模型与接口' : 'Model and API format',
        child: InkWell(
          key: const ValueKey('chat-connection'),
          onTap: busy ? null : onConnection,
          borderRadius: BorderRadius.circular(10),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: SizedBox(
              height: preferredSize.height,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (!compact &&
                            provider != null &&
                            MediaQuery.textScalerOf(context).scale(14) < 19)
                          Text(
                            provider!.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        Text(
                          title.isEmpty ? l.aiChat : title,
                          style: theme.textTheme.titleSmall,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                  const ui.AnxLineIcon(ui.AnxGlyph.down, size: 18),
                ],
              ),
            ),
          ),
        ),
      ),
      actions: [
        if (!compact)
          IconButton(
            tooltip: newChat,
            onPressed: () => onMenu(_ChatMenu.newChat),
            icon: const ui.AnxLineIcon(ui.AnxGlyph.edit, size: 20),
          ),
        PopupMenuButton<_ChatMenu>(
          icon: const ui.AnxLineIcon(ui.AnxGlyph.more),
          onSelected: onMenu,
          itemBuilder: (_) => [
            for (final (action, icon, label) in [
              if (compact)
                (_ChatMenu.history, Icons.history_rounded, l.history),
              if (compact) (_ChatMenu.newChat, Icons.edit_square, newChat),
              (_ChatMenu.font, Icons.format_size, l.aiChatFontSize),
              (_ChatMenu.settings, Icons.settings_outlined, l.settingsAi),
            ])
              PopupMenuItem(
                value: action,
                enabled: !busy || action != _ChatMenu.settings,
                child: Row(
                  children: [
                    Icon(icon, size: 18),
                    const SizedBox(width: 12),
                    Flexible(child: Text(label)),
                  ],
                ),
              ),
          ],
        ),
        ...trailing,
      ],
    );
  }
}

/// Connection edits are deliberately separate from composing and sending.
/// A format picked here is a draft until it is saved in the account editor.
Future<void> _showChatConnection(
  BuildContext context, {
  required List<AiProvider> providers,
  required AiProvider? current,
  required ValueChanged<String> select,
  required VoidCallback pickModel,
}) async {
  final l = L10n.of(context);
  final zh = l.chinese;
  await showDialog<void>(
    context: context,
    builder: (dialog) {
      void edit({AiProtocol? format, bool all = false}) {
        Navigator.pop(dialog);
        openAiProviderSettings(
          context,
          providerId: all ? null : current?.id,
          initialProtocol: format,
        );
      }

      return AlertDialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 24),
        title: Text(zh ? '模型与接口' : 'Model and API format'),
        scrollable: true,
        content: SizedBox(
          width: 400,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              AiProviderPicker(
                providers: providers,
                selected: current,
                title: zh ? '供应商' : 'Provider',
                showModel: false,
                onSelected: (id) {
                  Navigator.pop(dialog);
                  if (current?.id != id) select(id);
                },
                onManage: () => edit(all: true),
              ),
              if (current != null) ...[
                ListTile(
                  key: const ValueKey('chat-pick-model'),
                  title: Text(l.settingsAiProviderModel),
                  subtitle: Text(
                    current.model.isEmpty
                        ? l.settingsAiProviderSelectModel
                        : current.model,
                  ),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () {
                    Navigator.pop(dialog);
                    pickModel();
                  },
                ),
                const Divider(),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 6,
                  ),
                  child: Row(
                    children: [
                      Expanded(child: Text(zh ? '接口类型' : 'API format')),
                      const SizedBox(width: 6),
                      Flexible(
                        flex: 2,
                        child: AiProtocolPicker(
                          key: const ValueKey('chat-protocol'),
                          selected: current.protocol,
                          fixed:
                              current.id == zhipuPreset.id ||
                              current.protocol == AiProtocol.gemini,
                          onSelected: (format) => edit(format: format),
                        ),
                      ),
                    ],
                  ),
                ),
                ListTile(
                  title: Text(l.settingsAiProviderUrl),
                  subtitle: Text(
                    current.url.split('?').first,
                    style: Theme.of(dialog).textTheme.bodySmall,
                  ),
                  trailing: const Icon(Icons.edit_outlined, size: 19),
                  onTap: () => edit(),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 6,
                  ),
                  child: Text(
                    zh ? '更改默认模型或接口后，使用该配置的翻译、报告和语音问答也会随之更新。' : 'Changing the default model or format also affects translation, reports and voice chat using this profile.',
                    style: Theme.of(dialog).textTheme.bodySmall?.copyWith(
                      color: Theme.of(dialog).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => edit(all: true),
            child: Text(l.settingsAiProviders),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: Text(l.commonCancel),
          ),
        ],
      );
    },
  );
}
