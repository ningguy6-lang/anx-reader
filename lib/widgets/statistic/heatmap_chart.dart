import 'dart:math' as math;

import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/providers/statistic_data.dart';
import 'package:anx_reader/service/reading/local_reading_stats.dart';
import 'package:anx_reader/widgets/statistic/overview_style.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// The calendar shows one year at a time, without changing the all-time
/// totals. A day tap explicitly filters every panel and the AI period picker.
class HeatmapChart extends ConsumerStatefulWidget {
  const HeatmapChart({super.key, required this.view, required this.notes});
  final ReadingOverview view;
  final bool notes;
  @override
  ConsumerState<HeatmapChart> createState() => _HeatmapChartState();
}

class _HeatmapChartState extends ConsumerState<HeatmapChart> {
  late int _year = widget.view.chart.isSelectingDay
      ? widget.view.chart.date.year
      : (widget.notes
                    ? widget.view.history.lastNote
                    : widget.view.history.lastRead)
                ?.year ??
            widget.view.history.today.year;
  @override
  void didUpdateWidget(HeatmapChart oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.view.chart.isSelectingDay) _year = widget.view.chart.date.year;
  }

  @override
  Widget build(BuildContext context) {
    final view = widget.view, l = L10n.of(context);
    final colors = Theme.of(context).colorScheme;
    final color = widget.notes ? colors.tertiary : colors.primary;
    final first = DateTime.utc(_year);
    final monday = first.subtract(Duration(days: first.weekday - 1));
    final weeks =
        DateTime.utc(_year, 12, 31).difference(monday).inDays ~/ 7 + 1;
    final today = view.history.today;
    int value(DateTime day) => widget.notes
        ? (view.series[day]?.notes ?? 0)
        : (view.series[day]?.seconds ?? 0);
    final maxValue = view.series.keys
        .where((d) => d.year == _year)
        .map(value)
        .fold(1, math.max);
    Widget cell(DateTime d) {
      if (d.year != _year || d.isAfter(today)) return const SizedBox.shrink();
      final n = value(d);
      final chosen = view.chart.isSelectingDay && view.chart.date == d;
      final text =
          '${l.shortDate(d)}  ·  ${widget.notes ? l.statisticNotes(n) : l.duration(n)}';
      return Tooltip(
        message: text,
        child: InkWell(
          key: ValueKey('stats-day-${d.month}-${d.day}'),
          onTap: () => ref
              .read(readingOverviewProvider.notifier)
              .select(date: d, single: !chosen),
          child: Container(
            margin: const EdgeInsets.all(1.4),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(2.8),
              border: chosen
                  ? Border.all(color: colors.onSurface, width: 1.8)
                  : null,
              color: n == 0
                  ? colors.onSurface.withValues(alpha: .065)
                  : color.withValues(
                      alpha: .25 + .75 * math.sqrt(n / maxValue),
                    ),
            ),
          ),
        ),
      );
    }

    return Column(
      children: [
        Row(
          children: [
            IconButton(
              tooltip: l.stats('上一年', 'Previous year'),
              icon: const Icon(Icons.chevron_left),
              onPressed: _year > view.history.first.year
                  ? () => setState(() => _year--)
                  : null,
            ),
            Text('$_year', style: Theme.of(context).textTheme.titleSmall),
            IconButton(
              tooltip: l.stats('下一年', 'Next year'),
              icon: const Icon(Icons.chevron_right),
              onPressed: _year < today.year
                  ? () => setState(() => _year++)
                  : null,
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Align(
                alignment: AlignmentDirectional.centerEnd,
                child: StatCaption(
                  l.stats(
                    '颜色越深，${widget.notes ? "标注越多" : "阅读越久"}',
                    'Darker means more',
                  ),
                  maxLines: 2,
                ),
              ),
            ),
          ],
        ),
        SizedBox(
          height: 148,
          child: LayoutBuilder(
            builder: (context, c) {
              final width = math.max(weeks * 15.0, c.maxWidth - 30);
              final step = width / weeks;
              return Row(
                children: [
                  SizedBox(
                    width: 30,
                    child: Column(
                      children: [
                        const SizedBox(height: 22),
                        for (int i = 0; i < 7; i++)
                          SizedBox(
                            height: 18,
                            child: i.isEven
                                ? FittedBox(
                                    fit: BoxFit.scaleDown,
                                    child: StatCaption(l.weekdays[i]),
                                  )
                                : null,
                          ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: SingleChildScrollView(
                      key: ValueKey('calendar-$_year'),
                      scrollDirection: Axis.horizontal,
                      reverse: _year == today.year && today.month > 6,
                      child: SizedBox(
                        width: width,
                        child: Column(
                          children: [
                            SizedBox(
                              height: 22,
                              child: Stack(
                                children: [
                                  for (int m = 1; m <= 12; m++)
                                    Positioned(
                                      left:
                                          (DateTime.utc(
                                                _year,
                                                m,
                                              ).difference(monday).inDays ~/
                                              7) *
                                          step,
                                      child: StatCaption(l.stats('$m 月', '$m')),
                                    ),
                                ],
                              ),
                            ),
                            SizedBox(
                              height: 126,
                              child: Row(
                                children: [
                                  for (int w = 0; w < weeks; w++)
                                    Expanded(
                                      child: Column(
                                        children: [
                                          for (int d = 0; d < 7; d++)
                                            Expanded(
                                              child: cell(
                                                monday.add(
                                                  Duration(days: w * 7 + d),
                                                ),
                                              ),
                                            ),
                                        ],
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ],
    );
  }
}
