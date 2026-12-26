import 'package:anx_reader_ui/anx_ui.dart' as ui;
import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:flutter/material.dart';

extension StatsLabels on L10n {
  String stats(String zh, String en) => localeName.startsWith('zh') ? zh : en;
  String duration(int seconds) {
    final h = seconds ~/ 3600, m = seconds ~/ 60 % 60;
    if (h > 0) {
      return m == 0
          ? commonHoursFull(h)
          : '${commonHours(h)} ${commonMinutes(m)}';
    }
    if (m > 0 || seconds == 0) return commonMinutesFull(m);
    return commonSecondsFull(seconds);
  }

  List<String> get weekdays => [
    statisticMonday,
    statisticTuesday,
    statisticWednesday,
    statisticThursday,
    statisticFriday,
    statisticSaturday,
    statisticSunday,
  ];
  String days(int n) => stats('$n 天', n == 1 ? '1 day' : '$n days');
  String shortDate(DateTime d) => '${d.month}/${d.day}';
  String percent(int count, int total) =>
      total > 0 ? '${(100 * count / total).round()}%' : '—';
}

class StatsPanel extends StatelessWidget {
  const StatsPanel({super.key, required this.child, this.padding});
  final Widget child;
  final EdgeInsetsGeometry? padding;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final theme = ui.AnxTheme.maybeOf(context);
    return Material(
      color: theme?.panel ?? colors.surfaceContainer,
      shape: RoundedRectangleBorder(
        borderRadius: theme?.corners(18) ?? BorderRadius.circular(18),
        side: Prefs().eInkMode
            ? BorderSide(color: colors.outline)
            : BorderSide(color: theme?.line ?? Colors.transparent, width: .8),
      ),
      child: Padding(
        padding: padding ?? const EdgeInsets.all(18),
        child: child,
      ),
    );
  }
}

class PanelHeading extends StatelessWidget {
  const PanelHeading(this.title, {super.key, this.action});
  final String title;
  final Widget? action;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(minHeight: 40),
    child: Row(
      children: [
        Expanded(
          child: Text(
            title,
            style: Theme.of(context).textTheme.titleMedium
                ?.copyWith(fontWeight: FontWeight.w700),
          ),
        ),
        if (action != null) ...[const SizedBox(width: 6), action!],
      ],
    ),
  );
}

/// A compact single-choice control that keeps full touch targets on phones.
class StatsTabs<T> extends StatelessWidget {
  const StatsTabs({
    super.key,
    required this.labels,
    required this.value,
    required this.onChanged,
    this.fill = false,
  });
  final Map<T, String> labels;
  final T value;
  final ValueChanged<T> onChanged;
  final bool fill;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    Widget item(T id, String label) {
      final selected = value == id;
      final radius = BorderRadius.circular(10);
      final button = Semantics(
        selected: selected,
        button: true,
        child: Material(
          color: selected ? colors.primary : Colors.transparent,
          borderRadius: radius,
          child: InkWell(
            onTap: () => onChanged(id),
            borderRadius: radius,
            child: Container(
              constraints: BoxConstraints(
                minHeight: fill ? 40 : 34,
                minWidth: 44,
              ),
              alignment: fill ? Alignment.center : null,
              padding: EdgeInsets.symmetric(
                horizontal: fill ? 5 : 12,
                vertical: 7,
              ),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  label,
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 13,
                    color: selected
                        ? colors.onPrimary
                        : colors.onSurfaceVariant,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      return fill ? Expanded(child: button) : button;
    }

    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.onSurface.withValues(alpha: .05),
        borderRadius: BorderRadius.circular(13),
      ),
      child: Padding(
        padding: const EdgeInsets.all(3),
        child: Row(
          mainAxisSize: fill ? MainAxisSize.max : MainAxisSize.min,
          children: [
            for (final entry in labels.entries) item(entry.key, entry.value),
          ],
        ),
      ),
    );
  }
}

class StatCaption extends StatelessWidget {
  const StatCaption(this.text, {super.key, this.maxLines = 1, this.color});
  final String text;
  final int maxLines;
  final Color? color;
  @override
  Widget build(BuildContext context) => Text(
    text,
    maxLines: maxLines,
    overflow: TextOverflow.ellipsis,
    style: Theme.of(context).textTheme.bodySmall?.copyWith(
      color: color ?? Theme.of(context).colorScheme.onSurfaceVariant,
    ),
  );
}
