import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/models/ai_provider.dart';
import 'package:anx_reader/widgets/ai/thinking.dart';
import 'package:flutter/material.dart';

/// The same names and order appear in chat and in the account editor.
class AiProtocolPicker extends StatelessWidget {
  const AiProtocolPicker({
    super.key,
    required this.selected,
    required this.onSelected,
    this.includeGemini = false,
    this.fixed = false,
    this.builder,
  });

  final AiProtocol selected;
  final ValueChanged<AiProtocol>? onSelected;
  final bool includeGemini;
  final bool fixed;
  final Widget Function(Widget control)? builder;

  @override
  Widget build(BuildContext context) {
    final l = L10n.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final label = l.chinese ? '接口类型' : 'API format';
    final child = Container(
      constraints: const BoxConstraints(minHeight: 40),
      padding: const EdgeInsetsDirectional.only(start: 10, end: 6),
      decoration: BoxDecoration(
        color: colors.surfaceContainer,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Text(
              selected.label,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelLarge,
            ),
          ),
          const SizedBox(width: 4),
          Icon(
            fixed
                ? Icons.lock_outline_rounded
                : Icons.keyboard_arrow_down_rounded,
            size: fixed ? 14 : 18,
            color: colors.onSurfaceVariant,
          ),
        ],
      ),
    );
    final trigger = builder?.call(child) ?? child;
    if (fixed) {
      return Tooltip(
        message: l.chinese ? '该预设使用固定接口' : 'Fixed format for this preset',
        child: trigger,
      );
    }
    return PopupMenuButton<AiProtocol>(
      tooltip: label,
      enabled: onSelected != null,
      position: PopupMenuPosition.under,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      onSelected: (value) {
        if (value != selected) onSelected?.call(value);
      },
      itemBuilder: (_) => [
        for (final protocol
            in includeGemini ? AiProtocol.values : AiProtocol.chatFormats)
          CheckedPopupMenuItem(
            key: ValueKey('protocol-${protocol.code}'),
            value: protocol,
            checked: protocol == selected,
            child: Text(protocol.label),
          ),
      ],
      child: trigger,
    );
  }
}
