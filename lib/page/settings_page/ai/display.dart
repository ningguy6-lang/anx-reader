import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/enums/ai_chat_display_mode.dart';
import 'package:anx_reader/enums/ai_panel_position.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/widgets/ai/thinking.dart';
import 'package:anx_reader/widgets/settings/setting_focus.dart';
import 'package:flutter/material.dart';

import 'surface.dart';

String modeLabel(L10n l, AiChatDisplayMode mode) => switch (mode) {
  AiChatDisplayMode.adaptive => l.settingsAiChatDisplayModeAdaptive,
  AiChatDisplayMode.split => l.settingsAiChatDisplayModeSplit,
  AiChatDisplayMode.popup => l.settingsAiChatDisplayModePopup,
};

String positionLabel(L10n l, AiPanelPositionEnum position) =>
    position == AiPanelPositionEnum.right
    ? l.settingsAiPanelPositionRight
    : l.settingsAiPanelPositionBottom;

class AiDisplayPane extends StatelessWidget {
  const AiDisplayPane({super.key});

  @override
  Widget build(BuildContext context) {
    final l = L10n.of(context);
    final theme = Theme.of(context);
    final prefs = Prefs();
    return ListenableBuilder(
      listenable: prefs,
      builder: (context, _) {
        final mode = prefs.aiChatDisplayMode;
        final position = prefs.aiPanelPosition;
        final font = prefs.aiChatFontSize.clamp(10.0, 24.0);
        final popup =
            mode == AiChatDisplayMode.popup ||
            mode == AiChatDisplayMode.adaptive &&
                MediaQuery.sizeOf(context).width < 600;
        final layout = popup
            ? l.settingsAiChatDisplayModePopup
            : positionLabel(l, position);
        return AiPane(
          maxWidth: 640,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SettingFocus.mark(
                context,
                l.settingsAiChatDisplay,
                AiGroup(
                  title: l.settingsAiChatDisplayMode,
                  inset: 16,
                  children: [
                    Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        children: [
                          _PanelPreview(
                            popup: popup,
                            right: position == AiPanelPositionEnum.right,
                          ),
                          const SizedBox(height: 12),
                          Text(
                            mode == AiChatDisplayMode.adaptive
                                ? (l.chinese
                                      ? '窄窗口弹出，宽窗口分屏。当前窗口使用$layout。'
                                      : 'Narrow windows use a popup, wide windows split. Current layout · $layout')
                                : (l.chinese
                                      ? '下次在阅读页打开助手时生效'
                                      : 'Applies next time you open the assistant in a book.'),
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                    for (final option in AiChatDisplayMode.values)
                      AiRow(
                        modeLabel(l, option),
                        key: ValueKey('ai-mode-${option.code}'),
                        icon: switch (option) {
                          AiChatDisplayMode.adaptive => Icons.devices_rounded,
                          AiChatDisplayMode.split =>
                            Icons.vertical_split_outlined,
                          AiChatDisplayMode.popup => Icons.web_asset_rounded,
                        },
                        onTap: () => prefs.aiChatDisplayMode = option,
                        trailing: _Check(mode == option),
                      ),
                  ],
                ),
              ),
              if (mode != AiChatDisplayMode.popup)
                AiGroup(
                  title: l.settingsAiPanelPosition,
                  children: [
                    for (final pos in AiPanelPositionEnum.values)
                      AiRow(
                        positionLabel(l, pos),
                        key: ValueKey('ai-position-${pos.code}'),
                        icon: pos == AiPanelPositionEnum.right
                            ? Icons.border_right_rounded
                            : Icons.border_bottom_rounded,
                        onTap: () => prefs.aiPanelPosition = pos,
                        trailing: _Check(position == pos),
                      ),
                  ],
                ),
              AiGroup(
                title: l.aiChatFontSize,
                action: TextButton(
                  onPressed: font == 14
                      ? null
                      : () => prefs.aiChatFontSize = 14,
                  child: Text(l.commonReset),
                ),
                children: [
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      children: [
                        Text(
                          l.chinese
                              ? '逐段阅读，随时提问。'
                              : 'Read at your own pace and ask as you go.',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontSize: font,
                            height: 1.5,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            const Icon(Icons.text_decrease_rounded, size: 18),
                            Expanded(
                              child: Slider(
                                key: const ValueKey('ai-font'),
                                value: font,
                                min: 10,
                                max: 24,
                                divisions: 14,
                                label: font.round().toString(),
                                onChanged: (value) =>
                                    prefs.aiChatFontSize = value,
                              ),
                            ),
                            Text(
                              font.round().toString(),
                              style: theme.textTheme.titleSmall,
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}

class _Check extends StatelessWidget {
  const _Check(this.selected);
  final bool selected;
  @override
  Widget build(BuildContext context) => Semantics(
    checked: selected,
    inMutuallyExclusiveGroup: true,
    child: Icon(
      selected ? Icons.check_circle_rounded : Icons.circle_outlined,
      size: 20,
      color: selected
          ? Theme.of(context).colorScheme.primary
          : Theme.of(context).colorScheme.outlineVariant,
    ),
  );
}

class _PanelPreview extends StatelessWidget {
  const _PanelPreview({required this.popup, required this.right});
  final bool popup, right;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final panel = Container(
      decoration: BoxDecoration(
        color: colors.primaryContainer,
        border: Border.all(color: colors.primary.withValues(alpha: .55)),
        borderRadius: BorderRadius.circular(7),
      ),
      child: Center(
        child: Icon(
          Icons.auto_awesome_outlined,
          color: colors.onPrimaryContainer,
          size: 20,
        ),
      ),
    );
    final page = Padding(
      padding: const EdgeInsets.all(10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: [
          for (final width in [.45, .95, 1.0, .85, .94, .68])
            FractionallySizedBox(
              widthFactor: width,
              child: Container(height: 3, color: colors.outlineVariant),
            ),
        ],
      ),
    );
    return ExcludeSemantics(
      child: Container(
        width: 200,
        height: 124,
        padding: const EdgeInsets.all(6),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          color: colors.surfaceContainerLow,
          border: Border.all(color: colors.outlineVariant),
        ),
        child: popup
            ? Stack(
                fit: StackFit.expand,
                children: [
                  page,
                  Positioned(
                    left: 12,
                    bottom: 0,
                    right: 12,
                    height: 68,
                    child: panel,
                  ),
                ],
              )
            : Flex(
                direction: right ? Axis.horizontal : Axis.vertical,
                textDirection: TextDirection.ltr,
                children: [
                  Expanded(flex: 6, child: page),
                  Expanded(flex: 4, child: panel),
                ],
              ),
      ),
    );
  }
}
