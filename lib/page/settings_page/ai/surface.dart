import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/models/ai_provider.dart';
import 'package:anx_reader/widgets/settings/setting_focus.dart';
import 'package:anx_reader_ui/anx_ui.dart' as ui;
import 'package:flutter/material.dart';

Future<void> openAiSection(BuildContext context, String title, Widget body) =>
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => Scaffold(
          appBar: AppBar(title: Text(title)),
          body: SafeArea(child: body),
        ),
      ),
    );

/// Settings can occupy only the right pane of the desktop window. Use its
/// constraints, including when the reader pops a section into its own route.
class AiPane extends StatelessWidget {
  const AiPane({super.key, required this.child, this.maxWidth = 760});
  final Widget child;
  final double maxWidth;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, size) => SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        size.maxWidth < 480 ? 12 : 24,
        8,
        size.maxWidth < 480 ? 12 : 24,
        40,
      ),
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxWidth),
          child: SizedBox(width: double.infinity, child: child),
        ),
      ),
    ),
  );
}

class AiHeading extends StatelessWidget {
  const AiHeading(this.label, {super.key, this.action});
  final String label;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final title = Text(
      label,
      style: theme.textTheme.titleSmall?.copyWith(
        fontWeight: FontWeight.w600,
        color: theme.colorScheme.onSurfaceVariant,
      ),
    );
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(4, 12, 2, 8),
      child: action == null
          ? title
          : Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              children: [title, action!],
            ),
    );
  }
}

class AiGroup extends StatelessWidget {
  const AiGroup({
    super.key,
    required this.children,
    this.title,
    this.action,
    this.inset = 52,
  });
  final List<Widget> children;
  final String? title;
  final Widget? action;
  final double inset;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final line = colors.outlineVariant.withValues(alpha: .58);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (title != null) AiHeading(title!, action: action),
          Material(
            color: colors.surfaceContainerLowest,
            clipBehavior: Clip.antiAlias,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: BorderSide(color: line),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < children.length; i++) ...[
                  if (i > 0)
                    Divider(
                      height: 1,
                      color: line,
                      indent: inset,
                      endIndent: 14,
                    ),
                  children[i],
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// A compact entry for the AI overview. A long model or a large text scale
/// moves the detail under the label without shrinking the hit target.
class AiSettingLink extends StatelessWidget {
  const AiSettingLink({
    required this.glyph,
    required this.label,
    required this.detail,
    required this.onTap,
    this.action,
    this.anchor,
    this.model = false,
    super.key,
  });

  final ui.AnxGlyph glyph;
  final String label, detail;
  final VoidCallback onTap;
  final Widget? action;
  final String? anchor;
  final bool model;

  @override
  Widget build(BuildContext context) {
    final s = ui.AnxTheme.of(context);
    final text = Theme.of(context).textTheme;
    final heading = Text(
      label,
      style: text.titleSmall?.copyWith(
        fontWeight: FontWeight.w600,
        fontSize: 15,
      ),
    );
    final value = Text(
      detail,
      maxLines: model ? 3 : 2,
      overflow: TextOverflow.ellipsis,
      style: text.bodyMedium?.copyWith(color: s.secondary),
    );
    return SettingFocus.mark(
      context,
      anchor ?? label,
      LayoutBuilder(
        builder: (context, box) {
          final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
          final stack = model || box.maxWidth < 510 * scale;
          final wrapAction = action != null && box.maxWidth < 440 * scale;
          final item = InkWell(
            onTap: onTap,
            child: Padding(
              padding: EdgeInsetsDirectional.fromSTEB(
                16,
                14,
                wrapAction ? 16 : 12,
                14,
              ),
              child: Row(
                children: [
                  Container(
                    width: 34,
                    height: 34,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: s.ink ? s.panel : s.tint(.09),
                      borderRadius: s.corners(11),
                    ),
                    child: ui.AnxLineIcon(glyph, size: 20, color: s.accent),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: stack
                        ? Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              heading,
                              const SizedBox(height: 3),
                              value,
                            ],
                          )
                        : Row(
                            children: [
                              Expanded(child: heading),
                              const SizedBox(width: 14),
                              Expanded(
                                flex: 2,
                                child: Align(
                                  alignment: AlignmentDirectional.centerEnd,
                                  child: value,
                                ),
                              ),
                            ],
                          ),
                  ),
                  const SizedBox(width: 10),
                  ui.AnxLineIcon(
                    Directionality.of(context) == TextDirection.rtl
                        ? ui.AnxGlyph.left
                        : ui.AnxGlyph.right,
                    color: s.secondary,
                    size: 17,
                  ),
                ],
              ),
            ),
          );
          if (action == null) return item;
          if (wrapAction) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                item,
                Padding(
                  padding: const EdgeInsetsDirectional.fromSTEB(14, 0, 14, 10),
                  child: action!,
                ),
              ],
            );
          }
          return Row(
            children: [
              Expanded(child: item),
              Padding(
                padding: const EdgeInsetsDirectional.only(start: 4, end: 14),
                child: action!,
              ),
            ],
          );
        },
      ),
    );
  }
}

/// A full-width tap target. When the label or value is long, the detail wraps
/// underneath instead of competing with the switch or navigation affordance.
class AiRow extends StatelessWidget {
  const AiRow(
    this.label, {
    super.key,
    this.icon,
    this.description,
    this.trailing,
    this.onTap,
    this.anchor,
    this.navigation = true,
  });
  final String label;
  final IconData? icon;
  final String? description, anchor;
  final Widget? trailing;
  final VoidCallback? onTap;
  final bool navigation;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final text = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          label,
          style: theme.textTheme.bodyLarge?.copyWith(
            fontWeight: FontWeight.w500,
          ),
        ),
        if (description != null) ...[
          const SizedBox(height: 3),
          Text(
            description!,
            style: theme.textTheme.bodySmall?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
        ],
      ],
    );
    final symbol =
        trailing ??
        (onTap != null && navigation
            ? Icon(Icons.chevron_right_rounded, size: 21, color: colors.outline)
            : null);
    return SettingFocus.mark(
      context,
      anchor ?? label,
      InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 52),
          child: Padding(
            padding: EdgeInsetsDirectional.fromSTEB(
              16,
              description == null ? 6 : 12,
              12,
              description == null ? 6 : 12,
            ),
            child: LayoutBuilder(
              builder: (context, size) {
                final stack =
                    trailing != null &&
                    size.maxWidth < MediaQuery.textScalerOf(context).scale(190);
                return Row(
                  children: [
                    if (icon != null) ...[
                      Icon(icon, size: 21, color: colors.primary),
                      const SizedBox(width: 15),
                    ],
                    Expanded(
                      child: stack
                          ? Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                text,
                                const SizedBox(height: 6),
                                symbol!,
                              ],
                            )
                          : text,
                    ),
                    if (!stack && symbol != null) ...[
                      const SizedBox(width: 8),
                      ConstrainedBox(
                        constraints: BoxConstraints(
                          maxWidth: size.maxWidth * .6,
                        ),
                        child: symbol,
                      ),
                    ],
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

class AiServiceIcon extends StatelessWidget {
  const AiServiceIcon(this.provider, {super.key, this.size = 36});
  final AiProvider provider;
  final double size;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final logo = provider.logoAsset;
    final glyph = Icon(
      Icons.hub_outlined,
      color: colors.onPrimaryContainer,
      size: size * .58,
    );
    return Container(
      width: size,
      height: size,
      padding: EdgeInsets.all(size * .13),
      decoration: BoxDecoration(
        color: logo == null ? colors.primaryContainer : Colors.white,
        border: Border.all(color: colors.outlineVariant.withValues(alpha: .5)),
        borderRadius: BorderRadius.circular(size * .3),
      ),
      child: logo == null
          ? glyph
          : Image.asset(
              logo,
              fit: BoxFit.contain,
              errorBuilder: (_, __, ___) => glyph,
            ),
    );
  }
}

Future<bool> confirmAiChange(
  BuildContext context,
  String question,
  String action,
) async {
  final l = L10n.of(context);
  return await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          scrollable: true,
          title: Text(question),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: Text(l.commonCancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: Text(action),
            ),
          ],
        ),
      ) ??
      false;
}
