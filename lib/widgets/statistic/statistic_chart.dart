import 'dart:math' as math;

import 'package:anx_reader/enums/chart_mode.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/providers/statistic_data.dart';
import 'package:anx_reader/service/reading/local_reading_stats.dart';
import 'package:anx_reader/widgets/statistic/heatmap_chart.dart';
import 'package:anx_reader/widgets/statistic/overview_style.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

class StatisticChart extends ConsumerStatefulWidget {
  const StatisticChart(this.view, {super.key});
  final ReadingOverview view;
  @override
  ConsumerState<StatisticChart> createState() => _ChartState();
}

class _ChartState extends ConsumerState<StatisticChart> {
  bool? _chosenNotes;
  bool get _notes {
    if (_chosenNotes != null) return _chosenNotes!;
    final entries = widget.view.series.values;
    return entries.any((e) => e.notes > 0) &&
        !entries.any((e) => e.seconds > 0);
  }

  int? _hover;
  @override
  void didUpdateWidget(StatisticChart oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.view != widget.view) _hover = null;
  }

  @override
  Widget build(BuildContext context) {
    final l = L10n.of(context);
    final view = widget.view;
    final control = ref.read(readingOverviewProvider.notifier);
    final mode = view.chart.mode;
    final heat = mode == ChartMode.heatmap;
    final year = mode == ChartMode.year;
    final values = _notes ? view.noteSeries : view.chart.readingTime;
    final maxValue = values.fold(0, math.max);
    final peak = values.indexOf(maxValue);
    final active = !year && view.chart.isSelectingDay
        ? view.start.difference(view.frameStart).inDays
        : -1;
    final focus = _hover ?? (active >= 0 ? active : peak);
    String number(int n) => _notes ? '$n' : l.duration(n);
    String label(int i) {
      final d = view.frameStart.add(Duration(days: i));
      if (year) {
        return l.stats(
          '${i + 1} 月',
          MaterialLocalizations.of(context)
              .formatMonthYear(DateTime(d.year, i + 1)),
        );
      }
      return l.shortDate(d);
    }

    final hasData = heat
        ? view.series.values.any((e) => (_notes ? e.notes : e.seconds) > 0)
        : maxValue > 0;
    final latest = _notes ? view.history.lastNote : view.history.lastRead;
    return StatsPanel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          PanelHeading(
            heat
                ? l.stats('阅读日历', 'Activity calendar')
                : l.stats('阅读趋势', 'Reading trend'),
            action: StatsTabs<bool>(
              labels: {
                false: l.stats('时长', 'Time'),
                true: l.stats('标注', 'Notes'),
              },
              value: _notes,
              onChanged: (v) => setState(() {
                _chosenNotes = v;
                _hover = null;
              }),
            ),
          ),
          const SizedBox(height: 14),
          if (!hasData)
            SizedBox(
              height: 196,
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      _notes
                          ? Icons.edit_note_rounded
                          : Icons.bar_chart_rounded,
                      size: 36,
                      color: Theme.of(context).colorScheme.outline,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      _notes
                          ? l.stats('这段时间没有新增标注', 'No new notes in this period')
                          : l.stats('这段时间没有阅读记录', 'No reading in this period'),
                    ),
                    if (latest != null &&
                        !heat &&
                        (latest.isBefore(view.frameStart) ||
                            latest.isAfter(view.frameEnd)))
                      TextButton(
                        onPressed: () => control.select(date: latest),
                        child: Text(l.stats('查看最近记录', 'Latest activity')),
                      ),
                  ],
                ),
              ),
            )
          else if (heat)
            HeatmapChart(view: view, notes: _notes)
          else ...[
            Row(
              children: [
                Expanded(
                  child: StatCaption(
                    '${_hover == null && active < 0 ? l.stats("最高  ", "Peak  ") : ""}${label(focus)}  ·  ${number(values[focus])}',
                    color: Theme.of(context).colorScheme.primary,
                  ),
                ),
                StatCaption(
                  year
                      ? l.stats('点选查看月份', 'Select a month')
                      : l.stats('点选查看单日', 'Select a day'),
                ),
              ],
            ),
            const SizedBox(height: 12),
            SizedBox(
              height: 166,
              child: _Bars(
                view: view,
                values: values,
                maxValue: maxValue,
                notes: _notes,
                selected: _hover ?? active,
                onSelect: control.openBucket,
                onHover: (v) {
                  if (mounted && v != _hover) setState(() => _hover = v);
                },
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _Bars extends StatelessWidget {
  const _Bars({
    required this.view,
    required this.values,
    required this.maxValue,
    required this.notes,
    required this.selected,
    required this.onSelect,
    required this.onHover,
  });
  final ReadingOverview view;
  final List<int> values;
  final int maxValue, selected;
  final bool notes;
  final ValueChanged<int> onSelect;
  final ValueChanged<int?> onHover;

  @override
  Widget build(BuildContext context) {
    final l = L10n.of(context);
    final colors = Theme.of(context).colorScheme;
    final color = notes ? colors.tertiary : colors.primary;
    final count = values.length;
    final year = view.chart.mode == ChartMode.year;
    final week = view.chart.mode == ChartMode.week;
    final unit = notes || maxValue < 60 ? 1 : (maxValue < 3600 ? 60 : 3600);
    final suffix = notes
        ? ''
        : unit == 1
        ? l.stats('秒', 's')
        : unit == 60
        ? l.stats('分', 'm')
        : l.stats('时', 'h');
    final top = math.max(1, (maxValue / unit).ceil());
    final scale = top * unit;
    Widget tick(String label) =>
        FittedBox(fit: BoxFit.scaleDown, child: StatCaption(label));
    DateTime day(int i) => year
        ? DateTime.utc(view.frameStart.year, i + 1)
        : view.frameStart.add(Duration(days: i));
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 19, right: 8),
          child: SizedBox(
            width: 38,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                tick('$top$suffix'),
                if (top.isEven) tick('${top ~/ 2}$suffix'),
                tick('0'),
              ],
            ),
          ),
        ),
        Expanded(
          child: LayoutBuilder(
            builder: (context, c) {
              final step = c.maxWidth / count;
              final width = math.max(
                3.0,
                math.min(32.0, step * (week ? .42 : .62)),
              );
              final labels = <int>[
                for (int i = 0; i < count; i++)
                  if (week ||
                      (year && (step >= 22 || i.isEven)) ||
                      (!year &&
                          !week &&
                          (i == 0 ||
                              (i + 1) % 5 == 0 && i < count - 3 ||
                              i == count - 1)))
                    i,
              ];
              return Stack(
                children: [
                  Positioned.fill(
                    top: 8,
                    bottom: 28,
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        for (int i = 0; i < (top.isEven ? 3 : 2); i++)
                          Divider(
                            height: 1,
                            color: colors.outlineVariant.withValues(alpha: .55),
                          ),
                      ],
                    ),
                  ),
                  for (final i in labels)
                    Positioned(
                      bottom: 0,
                      left: ((i + .5) * step - 14).clamp(
                        0.0,
                        math.max(0.0, c.maxWidth - 28),
                      ),
                      width: 28,
                      child: Center(
                        child: tick(week ? l.weekdays[i] : '${i + 1}'),
                      ),
                    ),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (int i = 0; i < count; i++)
                        Expanded(
                          child: Builder(
                            builder: (context) {
                              final d = day(i);
                              final enabled = !d.isAfter(view.history.today);
                              final value = values[i];
                              final label =
                                  '${year ? MaterialLocalizations.of(context).formatMonthYear(d) : l.shortDate(d)}  ·  ${notes ? l.statisticNotes(value) : l.duration(value)}';
                              final focused = selected == i;
                              return MouseRegion(
                                onEnter: enabled ? (_) => onHover(i) : null,
                                onExit: (_) => onHover(null),
                                child: Semantics(
                                  button: enabled,
                                  label: label,
                                  selected: focused,
                                  child: Tooltip(
                                    message: label,
                                    excludeFromSemantics: true,
                                    child: InkWell(
                                      key: ValueKey('stats-bar-$i'),
                                      onTap: enabled ? () => onSelect(i) : null,
                                      borderRadius: BorderRadius.circular(8),
                                      child: Padding(
                                        padding: const EdgeInsets.only(
                                          top: 8,
                                          bottom: 28,
                                        ),
                                        child: Align(
                                          alignment: Alignment.bottomCenter,
                                          child: Container(
                                            width: width,
                                            height: value == 0
                                                ? 2
                                                : math.max(
                                                    4,
                                                    130 * value / scale,
                                                  ),
                                            decoration: BoxDecoration(
                                              color: !enabled
                                                  ? Colors.transparent
                                                  : value == 0
                                                  ? colors.outlineVariant
                                                  : color.withValues(
                                                      alpha:
                                                          focused ||
                                                              (selected < 0 &&
                                                                  value ==
                                                                      maxValue)
                                                          ? 1
                                                          : .60,
                                                    ),
                                              borderRadius:
                                                  const BorderRadius.vertical(
                                                    top: Radius.circular(6),
                                                  ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                    ],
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
