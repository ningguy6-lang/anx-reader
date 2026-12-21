import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/service/reading/local_reading_stats.dart';
import 'package:anx_reader/widgets/statistic/overview_style.dart';
import 'package:flutter/material.dart';

enum _Split { author, group, weekday }

class ReadingBreakdown extends StatefulWidget {
  const ReadingBreakdown(this.view, {super.key});
  final ReadingOverview view;
  @override
  State<ReadingBreakdown> createState() => _ReadingBreakdownState();
}

class _ReadingBreakdownState extends State<ReadingBreakdown> {
  _Split _by = _Split.author;
  bool _expanded = false;
  @override
  Widget build(BuildContext context) {
    final l = L10n.of(context);
    final view = widget.view;
    final colors = Theme.of(context).colorScheme;
    final weekdays = _by == _Split.weekday;
    final authors = _by == _Split.author;
    final shares = weekdays
        ? [
            for (final (i, time) in view.weekdays.indexed)
              (
                name: l.stats('周${l.weekdays[i]}', l.weekdays[i]),
                seconds: time,
                books: 0,
              ),
          ]
        : view.shares(authors: authors);
    final visible = weekdays || _expanded ? shares : shares.take(5);
    return StatsPanel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PanelHeading(l.stats('时间分布', 'Time split')),
          const SizedBox(height: 6),
          StatsTabs<_Split>(
            value: _by,
            fill: true,
            labels: {
              _Split.author: l.stats('作者', 'Author'),
              _Split.group: l.stats('分组', 'Group'),
              _Split.weekday: l.stats('星期', 'Weekday'),
            },
            onChanged: (choice) => setState(() {
              _by = choice;
              _expanded = false;
            }),
          ),
          if (shares.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 16),
              child: StatCaption(
                l.stats(
                  '本期没有可分配到在架图书的时长',
                  'No reading time for books on the shelf.',
                ),
                maxLines: 2,
              ),
            ),
          for (final item in visible)
            Padding(
              padding: const EdgeInsets.only(top: 15),
              child: Column(
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          item.name.isEmpty
                              ? (authors
                                    ? l.stats('未知作者', 'Unknown author')
                                    : l.stats('未分组', 'Ungrouped'))
                              : item.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodyMedium,
                        ),
                      ),
                      if (!weekdays) ...[
                        const SizedBox(width: 6),
                        StatCaption(l.statisticBooksRead(item.books)),
                      ],
                      const SizedBox(width: 10),
                      Flexible(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            l.duration(item.seconds),
                            style: Theme.of(context).textTheme.labelLarge,
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      SizedBox(
                        width: 40,
                        child: Align(
                          alignment: AlignmentDirectional.centerEnd,
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: StatCaption(
                              l.percent(item.seconds, view.seconds),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  LinearProgressIndicator(
                    value: view.seconds > 0 ? item.seconds / view.seconds : 0,
                    minHeight: 6,
                    borderRadius: BorderRadius.circular(20),
                    color: colors.primary,
                    backgroundColor: colors.primary.withValues(alpha: .09),
                  ),
                ],
              ),
            ),
          if (!weekdays && shares.length > 5)
            TextButton(
              onPressed: () => setState(() => _expanded = !_expanded),
              child: Text(
                _expanded
                    ? l.stats('收起', 'Show less')
                    : l.stats(
                        '全部 ${shares.length} 项',
                        'Show all ${shares.length}',
                      ),
              ),
            ),
          if (weekdays && view.seconds > 0)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: StatCaption(
                l.stats(
                  '工作日 ${l.duration(view.seconds - view.weekEnd)}  ·  周末 ${l.duration(view.weekEnd)}',
                  'Weekdays ${l.duration(view.seconds - view.weekEnd)}  ·  Weekend ${l.duration(view.weekEnd)}',
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class AnnotationSummary extends StatelessWidget {
  const AnnotationSummary(this.view, {super.key});
  final ReadingOverview view;
  @override
  Widget build(BuildContext context) {
    final l = L10n.of(context);
    final items = [
      (Icons.highlight_rounded, l.stats('高亮', 'Highlights'), view.highlights),
      (Icons.format_underlined, l.stats('划线', 'Underlines'), view.underlines),
      (
        Icons.bookmark_border_rounded,
        l.stats('书签', 'Bookmarks'),
        view.bookmarks,
      ),
      (Icons.edit_outlined, l.stats('附有想法', 'With comments'), view.thoughts),
    ];
    final colors = Theme.of(context).colorScheme;
    return StatsPanel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          PanelHeading(
            l.stats('笔记与标注', 'Notes & marks'),
            action: StatCaption(
              l.stats(
                '涉及 ${view.annotatedBooks} 本书',
                '${view.annotatedBooks} books',
              ),
            ),
          ),
          const SizedBox(height: 12),
          LayoutBuilder(
            builder: (context, c) {
              final cols = c.maxWidth < 410 ? 2 : 4;
              return Wrap(
                runSpacing: 16,
                children: [
                  for (final item in items)
                    SizedBox(
                      width: c.maxWidth / cols,
                      child: Row(
                        children: [
                          Icon(item.$1, size: 20, color: colors.tertiary),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                StatCaption(item.$2),
                                Text(
                                  '${item.$3}',
                                  style: Theme.of(context).textTheme.titleLarge
                                      ?.copyWith(fontWeight: FontWeight.bold),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              );
            },
          ),
          const SizedBox(height: 12),
          StatCaption(
            l.stats(
              '按创建时间统计。附有想法的标注也计入原类型。',
              'By creation date. Comments also count toward the original mark type.',
            ),
            maxLines: 3,
          ),
        ],
      ),
    );
  }
}

class ShelfSummary extends StatelessWidget {
  const ShelfSummary(this.history, {super.key});
  final LocalReadingHistory history;
  @override
  Widget build(BuildContext context) {
    final l = L10n.of(context);
    final colors = Theme.of(context).colorScheme;
    final items = [
      (l.stats('读完', 'Finished'), history.finished, colors.primary),
      (l.stats('在读', 'Reading'), history.inProgress, colors.tertiary),
      (l.stats('未读', 'Unread'), history.unread, colors.outlineVariant),
    ];
    return StatsPanel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          PanelHeading(
            l.stats('当前书架', 'Library now'),
            action: StatCaption(l.statisticBooksRead(history.shelfSize)),
          ),
          const SizedBox(height: 14),
          ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: SizedBox(
              height: 12,
              child: Row(
                children: [
                  for (final item in items)
                    if (item.$2 > 0)
                      Expanded(
                        flex: item.$2,
                        child: ColoredBox(
                          color: item.$3,
                          child: const SizedBox.expand(),
                        ),
                      ),
                  if (history.shelfSize == 0)
                    Expanded(
                      child: ColoredBox(
                        color: colors.outlineVariant,
                        child: const SizedBox.expand(),
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 18,
            runSpacing: 8,
            children: [
              for (final item in items)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.circle, size: 9, color: item.$3),
                    const SizedBox(width: 6),
                    Text(
                      '${item.$1}  ${item.$2}',
                      style: Theme.of(context).textTheme.labelLarge,
                    ),
                  ],
                ),
            ],
          ),
          const SizedBox(height: 12),
          StatCaption(
            l.stats(
              '累计阅读 ${l.duration(history.lifetimeSeconds)}  ·  按当前进度，98% 起算读完',
              'All time  ${l.duration(history.lifetimeSeconds)}  ·  Finished at 98% progress',
            ),
            maxLines: 3,
          ),
        ],
      ),
    );
  }
}
