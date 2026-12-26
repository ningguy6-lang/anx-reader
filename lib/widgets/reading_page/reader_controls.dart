import 'package:anx_reader_ui/anx_ui.dart' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../config/shared_preference_provider.dart';
import '../../l10n/generated/L10n.dart';
import '../../utils/platform_utils.dart';

/// Keep actions reachable while the content scrolls. Sliders and dropdowns
/// need finite constraints and cannot be measured with IntrinsicHeight.
class ReaderControlPanel extends StatelessWidget {
  const ReaderControlPanel({super.key, required this.toolbar, this.content});

  final Widget toolbar;
  final Widget? content;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(maxWidth: 600),
    child: ui.AnxSheetSurface(
      child: Material(
        type: MaterialType.transparency,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (content != null)
              Flexible(
                child: SingleChildScrollView(primary: false, child: content!),
              ),
            toolbar,
          ],
        ),
      ),
    ),
  );
}

class ReaderActions extends StatelessWidget {
  const ReaderActions(this.actions, {super.key});
  final List<(ui.AnxGlyph, String, VoidCallback)> actions;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      for (final (icon, label, run) in actions)
        Expanded(
          child: Tooltip(
            message: label,
            excludeFromSemantics: true,
            child: Semantics(
              button: true,
              label: label,
              onTap: run,
              excludeSemantics: true,
              child: InkWell(
                onTap: run,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 52),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      vertical: 6,
                      horizontal: 2,
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        ui.AnxLineIcon(icon),
                        if (Prefs().showActionLabels)
                          Text(
                            label,
                            textAlign: TextAlign.center,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.labelMedium,
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
    ],
  );
}

class SplitHandle extends StatefulWidget {
  const SplitHandle({
    super.key,
    required this.vertical,
    required this.start,
    required this.drag,
    required this.end,
  });
  final bool vertical;
  final VoidCallback start, end;
  final ValueChanged<double> drag;
  @override
  State<SplitHandle> createState() => _SplitHandleState();
}

class _SplitHandleState extends State<SplitHandle> {
  bool hover = false, focus = false;
  void move(double delta) {
    widget.start();
    widget.drag(delta);
    widget.end();
  }

  @override
  Widget build(BuildContext context) {
    final col = widget.vertical;
    final size = AnxPlatform.isDesktop ? 12.0 : 44.0;
    final color = Theme.of(context).colorScheme;
    return Semantics(
      label: L10n.of(context).resizeReader,
      onIncrease: () => move(16),
      onDecrease: () => move(-16),
      child: Focus(
        onFocusChange: (v) => setState(() => focus = v),
        onKeyEvent: (_, e) {
          if (e is KeyUpEvent) return KeyEventResult.ignored;
          final k = e.logicalKey;
          if (k ==
              (col
                  ? LogicalKeyboardKey.arrowLeft
                  : LogicalKeyboardKey.arrowUp)) {
            move(-16);
          } else if (k ==
              (col
                  ? LogicalKeyboardKey.arrowRight
                  : LogicalKeyboardKey.arrowDown)) {
            move(16);
          } else {
            return KeyEventResult.ignored;
          }
          return KeyEventResult.handled;
        },
        child: MouseRegion(
          cursor: col
              ? SystemMouseCursors.resizeColumn
              : SystemMouseCursors.resizeRow,
          onEnter: (_) => setState(() => hover = true),
          onExit: (_) => setState(() => hover = false),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onHorizontalDragStart: col ? (_) => widget.start() : null,
            onHorizontalDragUpdate: col ? (e) => widget.drag(e.delta.dx) : null,
            onHorizontalDragEnd: col ? (_) => widget.end() : null,
            onHorizontalDragCancel: col ? widget.end : null,
            onVerticalDragStart: col ? null : (_) => widget.start(),
            onVerticalDragUpdate: col ? null : (e) => widget.drag(e.delta.dy),
            onVerticalDragEnd: col ? null : (_) => widget.end(),
            onVerticalDragCancel: col ? null : widget.end,
            child: Container(
              width: col ? size : double.infinity,
              height: col ? double.infinity : size,
              color: focus || hover
                  ? color.primaryContainer
                  : Colors.transparent,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  if (col)
                    VerticalDivider(thickness: 1, color: color.outlineVariant)
                  else
                    Divider(thickness: 1, color: color.outlineVariant),
                  Container(
                    width: col ? 4 : 36,
                    height: col ? 36 : 4,
                    decoration: BoxDecoration(
                      color: focus || hover ? color.primary : color.outline,
                      borderRadius: BorderRadius.circular(4),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
