import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/service/reading/local_reading_stats.dart';
import 'package:anx_reader/widgets/statistic/overview_style.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class ReadingSummary extends StatelessWidget {
  const ReadingSummary(this.view, {super.key});
  final ReadingOverview view;
  @override
  Widget build(BuildContext context) {
    final l = L10n.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final delta = view.seconds - (view.previous ?? 0);
    final before = l.stats('前 ${view.span} 天', 'Prior ${view.span}d');
    final comparison = view.previous == null
        ? l.stats(
            '自 ${view.start.year}/${l.shortDate(view.start)} 起',
            'Since ${view.start.year}/${l.shortDate(view.start)}',
          )
        : delta == 0
        ? l.stats('与$before持平', 'Same as $before')
        : '${l.stats("较", "vs ")}$before  ${delta > 0 ? "+" : "−"}${l.duration(delta.abs())}';
    final lastDelta = view.notes - (view.previousNotes ?? 0);
    final items = [
      (
        Icons.schedule_rounded,
        l.stats('阅读时长', 'Reading time'),
        l.duration(view.seconds),
        comparison,
      ),
      (
        Icons.calendar_month_outlined,
        l.stats('阅读天数', 'Active days'),
        l.days(view.activeDays),
        l.stats(
          '阅读日均 ${l.duration(view.average)}',
          'Per active day  ${l.duration(view.average)}',
        ),
      ),
      (
        Icons.menu_book_rounded,
        l.stats('读过书籍', 'Books read'),
        l.statisticBooksRead(view.booksRead),
        view.unlisted > 0
            ? l.stats('仅统计在架图书', 'On shelf only')
            : l.stats(
                '每本平均 ${view.booksRead > 0 ? l.duration((view.seconds / view.booksRead).round()) : "—"}',
                'Per book  ${view.booksRead > 0 ? l.duration((view.seconds / view.booksRead).round()) : "—"}',
              ),
      ),
      (
        Icons.edit_note_rounded,
        l.stats('新增标注', 'New annotations'),
        '${view.notes}',
        view.previousNotes == null
            ? l.stats(
                '涉及 ${view.annotatedBooks} 本书',
                '${view.annotatedBooks} books',
              )
            : '${l.stats("较", "vs ")}$before  ${lastDelta > 0 ? "+" : ""}$lastDelta',
      ),
    ];
    return LayoutBuilder(
      builder: (context, c) {
        final columns = c.maxWidth >= 720 ? 4 : 2;
        final gap = c.maxWidth > 720 ? 14.0 : 10.0;
        final w = (c.maxWidth - gap * (columns - 1)) / columns;
        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: [
            for (final (i, item) in items.indexed)
              SizedBox(
                key: ValueKey('stats-total-$i'),
                width: w,
                child: Material(
                  color: i == 0 && !Prefs().eInkMode
                      ? colors.primary
                      : colors.surfaceContainer,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(18),
                    side: Prefs().eInkMode
                        ? BorderSide(color: colors.outline)
                        : BorderSide.none,
                  ),
                  child: Builder(
                    builder: (context) {
                      final inverse = i == 0 && !Prefs().eInkMode;
                      final fg = inverse ? colors.onPrimary : colors.onSurface;
                      final muted = inverse
                          ? fg.withValues(alpha: .88)
                          : colors.onSurfaceVariant;
                      Widget line(Widget text, double height) => SizedBox(
                        height: height,
                        child: Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: FittedBox(fit: BoxFit.scaleDown, child: text),
                        ),
                      );
                      return Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: w < 180 ? 13 : 20,
                          vertical: w < 180 ? 12 : 17,
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            line(
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    item.$1,
                                    size: 18,
                                    color: inverse ? fg : colors.primary,
                                  ),
                                  const SizedBox(width: 7),
                                  Text(
                                    item.$2,
                                    style: theme.textTheme.labelLarge?.copyWith(
                                      color: muted,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ],
                              ),
                              21,
                            ),
                            const SizedBox(height: 5),
                            line(
                              Text(
                                item.$3,
                                style: theme.textTheme.headlineMedium?.copyWith(
                                  color: fg,
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: -.6,
                                ),
                              ),
                              w < 180 ? 34 : 41,
                            ),
                            const SizedBox(height: 5),
                            line(StatCaption(item.$4, color: muted), 18),
                          ],
                        ),
                      );
                    },
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

class ReadingHabits extends StatelessWidget {
  const ReadingHabits(this.view, {super.key});
  final ReadingOverview view;

  Future<void> _setGoal(BuildContext context, int current) async {
    final goal = await showDialog<int>(
      context: context,
      builder: (_) => _GoalDialog(current),
    );
    if (goal == null || goal == current || !context.mounted) return;
    if (!await Prefs().saveReadingGoal(goal) && context.mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(L10n.of(context).commonError)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = L10n.of(context);
    final colors = Theme.of(context).colorScheme;
    final theme = Theme.of(context).textTheme;
    final peak = view.peak;
    final daily = view.perDay;
    final complete = view.end == view.history.today;
    return ListenableBuilder(
      listenable: Prefs(),
      builder: (context, _) {
        final goal = Prefs().readingGoalMinutes;
        final met = view.goalDays(goal);
        final remaining = goal * 60 - (view.days[view.history.today] ?? 0);
        final showGoal = goal > 0 && complete;
        Widget measure(String title, String number) => Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              FittedBox(fit: BoxFit.scaleDown, child: StatCaption(title)),
              const SizedBox(height: 6),
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  number,
                  style: theme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
        );
        Widget progress(
          String label,
          String detail,
          double ratio,
          Color color,
        ) => Column(
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.bodyMedium,
                  ),
                ),
                const SizedBox(width: 6),
                Flexible(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      detail,
                      style: theme.labelLarge?.copyWith(color: color),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 7),
            LinearProgressIndicator(
              minHeight: 7,
              borderRadius: BorderRadius.circular(20),
              color: color,
              backgroundColor: color.withValues(alpha: .11),
              value: ratio,
            ),
          ],
        );
        return StatsPanel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              PanelHeading(
                l.stats('阅读习惯', 'Habits'),
                action: TextButton.icon(
                  key: const ValueKey('stats-goal'),
                  style: TextButton.styleFrom(
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                  ),
                  icon: const Icon(Icons.flag_outlined, size: 17),
                  onPressed: () => _setGoal(context, goal),
                  label: Text(
                    goal > 0
                        ? l.stats('每日 $goal 分钟', '$goal min/day')
                        : l.stats('设置每日目标', 'Set a goal'),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 196),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Row(
                      children: [
                        measure(
                          l.stats('自然日均', 'Daily avg.'),
                          l.duration(daily),
                        ),
                        measure(
                          l.stats(complete ? '当前连读' : '期末连读', 'Streak'),
                          l.days(view.streak),
                        ),
                        measure(
                          l.stats('最长连读', 'Best streak'),
                          l.days(view.best),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    progress(
                      l.stats('阅读覆盖率', 'Active days'),
                      '${view.activeDays}/${view.span}  ·  ${l.percent(view.activeDays, view.span)}',
                      view.activeDays / view.span,
                      colors.primary,
                    ),
                    const SizedBox(height: 10),
                    if (goal > 0)
                      progress(
                        l.stats('目标达标天数', 'Goal days'),
                        '$met/${view.span}  ·  ${l.percent(met, view.span)}',
                        met / view.span,
                        colors.tertiary,
                      )
                    else
                      progress(
                        l.stats('周末时长占比', 'Weekend share'),
                        l.percent(view.weekEnd, view.seconds),
                        view.seconds == 0 ? 0 : view.weekEnd / view.seconds,
                        colors.tertiary,
                      ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Icon(
                          showGoal ? Icons.flag_outlined : Icons.bolt_rounded,
                          size: 17,
                          color: colors.primary,
                        ),
                        const SizedBox(width: 4),
                        Expanded(
                          child: StatCaption(
                            showGoal
                                ? (remaining <= 0
                                      ? l.stats('今日目标已达成', 'Daily goal reached')
                                      : l.stats(
                                          '今日还差 ${l.duration(remaining)} 达标',
                                          '${l.duration(remaining)} left today',
                                        ))
                                : peak == null
                                ? l.stats(
                                    '本期暂无阅读记录',
                                    'No activity in this period',
                                  )
                                : l.stats(
                                    '单日最高  ${peak.year}/${l.shortDate(peak)}  ·  ${l.duration(view.peakTime)}',
                                    'Peak  ${l.shortDate(peak)}  ·  ${l.duration(view.peakTime)}',
                                  ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _GoalDialog extends StatefulWidget {
  const _GoalDialog(this.current);
  final int current;
  @override
  State<_GoalDialog> createState() => _GoalDialogState();
}

class _GoalDialogState extends State<_GoalDialog> {
  late final field = TextEditingController(
    text: widget.current > 0 ? widget.current.toString() : '',
  );
  @override
  void dispose() {
    field.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = L10n.of(context);
    final minutes = int.tryParse(field.text) ?? 0;
    final valid = minutes >= 1 && minutes <= 1440;
    return AlertDialog(
      scrollable: true,
      title: Text(l.stats('每日阅读目标', 'Daily reading goal')),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            l.stats(
              '按当前目标计算所选时间内的达标天数。',
              'Goal days are calculated using this target for the selected period.',
            ),
          ),
          const SizedBox(height: 16),
          TextField(
            key: const ValueKey('stats-goal-input'),
            controller: field,
            keyboardType: TextInputType.number,
            inputFormatters: [
              FilteringTextInputFormatter.digitsOnly,
              LengthLimitingTextInputFormatter(4),
            ],
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              border: const OutlineInputBorder(),
              labelText: l.stats('分钟 / 天', 'Minutes per day'),
              errorText: !valid && field.text.isNotEmpty ? '1 – 1440' : null,
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            children: [
              for (final choice in [10, 20, 30, 45, 60])
                ChoiceChip(
                  label: Text('$choice'),
                  selected: minutes == choice,
                  showCheckmark: false,
                  onSelected: (_) => setState(() => field.text = '$choice'),
                ),
            ],
          ),
        ],
      ),
      actions: [
        if (widget.current > 0)
          TextButton(
            onPressed: () => Navigator.pop(context, 0),
            child: Text(l.stats('关闭目标', 'Turn off')),
          ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l.commonCancel),
        ),
        FilledButton(
          key: const ValueKey('stats-goal-save'),
          onPressed: valid ? () => Navigator.pop(context, minutes) : null,
          child: Text(l.commonSave),
        ),
      ],
    );
  }
}
