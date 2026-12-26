part of 'ai_chat_stream.dart';

class _ChatComposer extends StatelessWidget {
  const _ChatComposer({
    required this.controller,
    required this.focus,
    required this.streaming,
    required this.onChanged,
    required this.onSend,
    required this.onStop,
    required this.status,
    required this.notice,
    required this.onStatus,
    required this.tools,
    required this.search,
    required this.effort,
    required this.prompts,
    required this.onPrompt,
    required this.canDictate,
    required this.onReport,
    required this.onDismissTask,
  });

  final TextEditingController controller;
  final FocusNode focus;
  final bool streaming, notice, canDictate;
  final String status;
  final VoidCallback? onSend, onStatus, onReport, onDismissTask;
  final VoidCallback onStop;
  final ValueChanged<String> onChanged;
  final ValueChanged<ChatPrompt> onPrompt;
  final List<ChatPrompt> prompts;
  final Widget? tools, search, effort;

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (!AnxPlatform.isDesktop ||
        (event.logicalKey != LogicalKeyboardKey.enter &&
            event.logicalKey != LogicalKeyboardKey.numpadEnter) ||
        HardwareKeyboard.instance.isShiftPressed ||
        !controller.value.composing.isCollapsed) {
      return KeyEventResult.ignored;
    }
    if (event is KeyDownEvent && !streaming) onSend?.call();
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final l = L10n.of(context);
    final theme = Theme.of(context);
    final s = ui.AnxTheme.of(context);
    final colors = theme.colorScheme;
    final zh = l.chinese;
    final tint = notice ? colors.primary : colors.onSurfaceVariant;
    Widget shortcuts([MenuController? menu]) => PopupMenuButton<ChatPrompt>(
      key: const ValueKey('chat-prompts'),
      tooltip: zh ? '快捷任务' : 'Shortcuts',
      icon: const ui.AnxLineIcon(ui.AnxGlyph.spark, size: 21),
      onSelected: (prompt) {
        menu?.close();
        onPrompt(prompt);
      },
      itemBuilder: (_) => [
        for (final item in prompts)
          PopupMenuItem(
            value: item,
            child: Row(
              children: [
                Icon(item.icon, size: 18),
                const SizedBox(width: 10),
                Flexible(child: Text(item.label)),
              ],
            ),
          ),
        if (onReport != null)
          PopupMenuItem(
            onTap: () {
              menu?.close();
              onReport!();
            },
            child: Text(l.menuEvidence),
          ),
      ],
    );
    final voice = canDictate && !streaming
        ? DictationButton(controller: controller, onChanged: onChanged)
        : null;
    final send = IconButton.filled(
      key: const ValueKey('chat-send'),
      tooltip: streaming
          ? l.aiStopResponse
          : AnxPlatform.isDesktop
          ? (zh
                ? 'Enter 发送，Shift + Enter 换行'
                : 'Enter to send, Shift + Enter for a new line')
          : l.aiSendMessage,
      icon: Icon(streaming ? Icons.stop : Icons.send, size: 19),
      onPressed: streaming ? onStop : onSend,
    );

    return LayoutBuilder(
      builder: (context, box) {
        // The bottom reader pane can be just 200 px tall, including its header.
        final short =
            box.maxHeight - MediaQuery.paddingOf(context).bottom < 178;
        final tight = box.maxWidth < 328;
        final statusLine = Material(
          color: notice
              ? colors.primaryContainer.withValues(alpha: .38)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(10),
          child: Tooltip(
            message: status,
            child: InkWell(
              key: const ValueKey('chat-scope'),
              borderRadius: BorderRadius.circular(10),
              onTap: streaming ? null : onStatus,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
                child: Row(
                  children: [
                    Icon(
                      notice
                          ? Icons.info_outline_rounded
                          : Icons.shield_outlined,
                      size: 15,
                      color: tint,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        status,
                        key: const ValueKey('chat-recipient'),
                        maxLines: short
                            ? 1
                            : box.maxHeight < 220
                            ? 2
                            : 3,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(color: tint),
                      ),
                    ),
                    if (onStatus != null && !streaming)
                      Icon(Icons.chevron_right, size: 17, color: tint),
                    if (onDismissTask != null)
                      IconButton(
                        tooltip: zh ? '仅发送文字' : 'Send text only',
                        icon: const Icon(Icons.close_rounded, size: 18),
                        onPressed: onDismissTask,
                      ),
                  ],
                ),
              ),
            ),
          ),
        );
        final toolbar = Row(
          children: [
            shortcuts(),
            if (search != null) Flexible(child: search!),
            if (effort != null) ...[
              const SizedBox(width: 4),
              Flexible(child: effort!),
            ],
            if (tools != null) tools!,
          ],
        );
        // Keep the controls in this tree so a model/permission change also
        // updates an open compact menu. It must not hold a stale delivery plan.
        final more = MenuAnchor(
          builder: (context, menu, _) => IconButton(
            key: const ValueKey('chat-options'),
            tooltip: zh ? '对话选项' : 'Chat options',
            icon: Icon(
              menu.isOpen
                  ? Icons.close_rounded
                  : Icons.add_circle_outline_rounded,
              size: 21,
            ),
            onPressed: () => menu.isOpen ? menu.close() : menu.open(),
          ),
          menuChildren: [
            Builder(
              builder: (context) => SizedBox(
                width: 360,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(status, style: theme.textTheme.bodySmall),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          shortcuts(MenuController.maybeOf(context)),
                          ?search,
                          ?effort,
                          ?tools,
                          ?voice,
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        );
        return SafeArea(
          top: false,
          minimum: EdgeInsets.fromLTRB(
            tight ? 6 : 12,
            2,
            tight ? 6 : 12,
            short ? 2 : 10,
          ),
          child: Material(
            key: const ValueKey('aiChatComposer'),
            color: chatCardColor(s),
            shape: RoundedRectangleBorder(
              borderRadius: s.corners(25),
              side: BorderSide(color: s.line),
            ),
            clipBehavior: Clip.antiAlias,
            child: Padding(
              padding: EdgeInsets.fromLTRB(tight ? 4 : 8, 3, 6, 3),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (box.maxHeight >= 102) statusLine,
                  Flexible(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        if (short || tight) more,
                        Expanded(
                          child: Focus(
                            canRequestFocus: false,
                            onKeyEvent: _handleKey,
                            child: TextField(
                              key: const ValueKey('chat-input'),
                              controller: controller,
                              focusNode: focus,
                              onChanged: onChanged,
                              minLines: 1,
                              maxLines: short ? 1 : 4,
                              textInputAction: TextInputAction.newline,
                              decoration: InputDecoration(
                                hintText: l.aiHintInputPlaceholder,
                                hintMaxLines: 1,
                                isDense: true,
                                filled: false,
                                contentPadding: const EdgeInsets.symmetric(
                                  vertical: 13,
                                  horizontal: 8,
                                ),
                                border: InputBorder.none,
                                enabledBorder: InputBorder.none,
                                focusedBorder: InputBorder.none,
                              ),
                            ),
                          ),
                        ),
                        if (!short && !tight && voice != null) voice,
                        send,
                      ],
                    ),
                  ),
                  if (!short && !tight) toolbar,
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
