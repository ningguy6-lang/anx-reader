import 'package:anx_reader/enums/chart_mode.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/providers/statistic_data.dart';
import 'package:anx_reader/service/reading/local_reading_stats.dart';
import 'package:anx_reader/widgets/statistic/overview_style.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

class PeriodSelector extends ConsumerWidget {
  const PeriodSelector(this.view, {super.key});
  final ReadingOverview view;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = L10n.of(context);
    final mode = view.chart.mode;
    final control = ref.read(readingOverviewProvider.notifier);
    final today = view.history.today;
    final day = view.chart.date;
    final all = mode == ChartMode.heatmap;
    final single = view.chart.isSelectingDay;
    final dateLabel = switch (mode) {
      ChartMode.week =>
        '${view.frameStart.year}/${l.shortDate(view.frameStart)} – ${view.frameEnd.year == view.frameStart.year ? '' : "${view.frameEnd.year}/"}${l.shortDate(view.frameEnd)}',
      ChartMode.month => l.stats(
        '${day.year} 年 ${day.month} 月',
        MaterialLocalizations.of(context).formatMonthYear(day),
      ),
      ChartMode.year => l.stats('${day.year} 年', '${day.year}'),
      ChartMode.heatmap => l.statisticAllTime,
    };
    final segments = StatsTabs<ChartMode>(
      key: const ValueKey('stats-modes'),
      fill: true,
      labels: {
        ChartMode.week: l.statisticWeek,
        ChartMode.month: l.statisticMonth,
        ChartMode.year: l.statisticYear,
        ChartMode.heatmap: l.stats('全部', l.statisticAll),
      },
      value: mode,
      onChanged: (next) =>
          control.select(mode: next, date: next == mode || all ? today : day),
    );
    Future<void> pick() async {
      final earliest = view.history.first;
      final choice = await showDatePicker(
        context: context,
        firstDate: DateTime(earliest.year < 2024 ? earliest.year : 2024),
        lastDate: DateTime(today.year, today.month, today.day),
        initialDate: DateTime(day.year, day.month, day.day),
      );
      if (choice != null && context.mounted) {
        control.select(date: choice, single: all || single);
      }
    }

    final nav = Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        if (!all && !single)
          IconButton(
            key: const ValueKey('stats-prev'),
            tooltip: l.stats('上一周期', 'Previous period'),
            onPressed: view.frameStart.isAfter(view.history.first)
                ? () => control.shift(-1)
                : null,
            icon: const Icon(Icons.chevron_left_rounded),
          ),
        Flexible(
          child: TextButton.icon(
            onPressed: pick,
            icon: const Icon(Icons.calendar_today_outlined, size: 16),
            label: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                single ? '${day.year}/${l.shortDate(day)}' : dateLabel,
              ),
            ),
          ),
        ),
        if (single)
          TextButton.icon(
            key: const ValueKey('stats-clear-day'),
            onPressed: () => control.select(),
            icon: const Icon(Icons.close, size: 16),
            label: Text(l.stats('取消单日', 'Clear day')),
          )
        else if (!all)
          IconButton(
            key: const ValueKey('stats-next'),
            tooltip: l.stats('下一周期', 'Next period'),
            onPressed: view.frameEnd.isBefore(today)
                ? () => control.shift(1)
                : null,
            icon: const Icon(Icons.chevron_right_rounded),
          ),
        if (!single && !all && view.frameEnd.isBefore(today))
          IconButton(
            tooltip: l.stats('回到当前周期', 'Current period'),
            icon: const Icon(Icons.today_outlined, size: 19),
            onPressed: () => control.select(date: today),
          ),
      ],
    );
    return LayoutBuilder(
      builder: (context, c) {
        if (c.maxWidth < 535) {
          return Column(children: [segments, nav]);
        }
        return Row(
          children: [
            SizedBox(width: 236, child: segments),
            const SizedBox(width: 6),
            Expanded(child: nav),
          ],
        );
      },
    );
  }
}
