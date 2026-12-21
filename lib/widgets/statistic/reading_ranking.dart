import 'dart:math' as math;

import 'package:anx_reader/dao/book.dart';
import 'package:anx_reader/dao/reading_time.dart';
import 'package:anx_reader/dao/reading_time_edits.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/models/book.dart';
import 'package:anx_reader/page/book_detail.dart';
import 'package:anx_reader/providers/heatmap_data.dart';
import 'package:anx_reader/providers/last_read_book_provider.dart';
import 'package:anx_reader/providers/reading_duration_trend_provider.dart';
import 'package:anx_reader/providers/reading_streak_provider.dart';
import 'package:anx_reader/providers/statistic_data.dart';
import 'package:anx_reader/providers/total_reading_time.dart';
import 'package:anx_reader/service/reading/local_reading_stats.dart';
import 'package:anx_reader/service/vault/session.dart';
import 'package:anx_reader/widgets/bookshelf/book_cover.dart';
import 'package:anx_reader/widgets/statistic/overview_style.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_slidable/flutter_slidable.dart';

enum _Order { time, days, notes, progress }

class ReadingRanking extends ConsumerStatefulWidget {
  const ReadingRanking(this.view, {super.key});
  final ReadingOverview view;
  @override
  ConsumerState<ReadingRanking> createState() => _RankingState();
}

class _RankingState extends ConsumerState<ReadingRanking> {
  _Order _order = _Order.time;
  int _page = 0;
  static const _size = 6;
  String _query = '';
  bool _search = false;
  @override
  void didUpdateWidget(ReadingRanking oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.view != widget.view) _page = 0;
  }

  bool _busy = false;
  void _message() {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(L10n.of(context).timeChanged)));
  }

  Future<bool> _confirm(String title, String details) async {
    final l = L10n.of(context);
    return await showDialog<bool>(
          context: context,
          builder: (c) => AlertDialog(
            scrollable: true,
            title: Text(title),
            content: Text(details),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(c, false),
                child: Text(l.commonCancel),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(c, true),
                child: Text(l.commonDelete),
              ),
            ],
          ),
        ) ??
        false;
  }

  Future<void> _run(Future<bool> Function() edit) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      if (!await edit()) return;
      VaultSession.device.schedule();
    } catch (_) {
      if (mounted) _message();
    } finally {
      if (mounted) {
        ref.invalidate(heatmapDataProvider);
        ref.invalidate(lastReadBookProvider);
        ref.invalidate(readingDurationTrendProvider);
        ref.invalidate(readingStreakProvider);
        ref.invalidate(totalReadingTimeProvider);
        ref.read(readingOverviewProvider.notifier).reload();
        ref.invalidate(readingTrashProvider);
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _delete(
    Book book,
    int seconds,
    TimePeriod range,
  ) => _run(() async {
    final db = await readingTimeDao.database;
    final edit = await TimeEdit.preview(db, book.id, book.filePath, range);
    if (!mounted) return false;
    if (edit.seconds != seconds) throw StateError('changed');
    final l = L10n.of(context);
    final days =
        edit.rows
            .map((r) => r['date'].toString().split('T').first)
            .toSet()
            .toList()
          ..sort();
    final label = range.start == null
        ? l.statisticAllTime
        : '${range.start} – ${range.end}';
    final info =
        '${book.title}\n$label\n${days.first} – ${days.last}  ·  ${l.statisticDaysOfReading(days.length)}\n${l.duration(seconds)}\n\n${l.timeNotice}';
    if (!await _confirm(l.timeRemove, info) || !mounted) return false;
    if (range.start == null &&
        (!await _confirm(l.timeAllConfirm, book.title) || !mounted)) {
      return false;
    }
    await edit.commit(db);
    return true;
  });

  Future<void> _open(Book book) async {
    try {
      final current = await bookDao.selectBookById(book.id);
      if (!mounted) return;
      if (current.isDeleted ||
          current.filePath != book.filePath ||
          current.createTime != book.createTime) {
        _message();
        return;
      }
      await Navigator.push(
        context,
        MaterialPageRoute<void>(builder: (_) => BookDetail(book: current)),
      );
      if (mounted) await ref.read(readingOverviewProvider.notifier).reload();
    } catch (_) {
      if (mounted) _message();
    }
  }

  @override
  Widget build(BuildContext context) {
    final view = widget.view;
    final l = L10n.of(context);
    final colors = Theme.of(context).colorScheme;
    final order = {
      _Order.time: l.stats('时长', 'Time'),
      _Order.days: l.stats('天数', 'Days'),
      _Order.notes: l.stats('标注', 'Notes'),
      _Order.progress: l.stats('当前进度', 'Progress'),
    };
    num score(BookActivity b) => switch (_order) {
      _Order.time => b.seconds,
      _Order.days => b.days,
      _Order.notes => b.notes,
      _Order.progress => b.book.readingPercentage,
    };
    final books =
        view.books
            .where(
              (b) =>
                  (_order == _Order.notes ? b.notes > 0 : b.seconds > 0) &&
                  (_query.isEmpty ||
                      '${b.book.title} ${b.book.author}'.toLowerCase().contains(
                        _query,
                      )),
            )
            .toList()
          ..sort((a, b) {
            final key = score(b).compareTo(score(a));
            if (key != 0) return key;
            final seconds = b.seconds.compareTo(a.seconds);
            return seconds != 0
                ? seconds
                : a.book.title.compareTo(b.book.title);
          });
    final range = TimePeriod.forView(
      view.chart.date,
      view.chart.mode,
      view.chart.isSelectingDay,
    );
    final trash = ref.watch(readingTrashProvider);
    final pages = (books.length / _size).ceil();
    final page = math.min(_page, math.max(0, pages - 1));
    Widget row(int i) {
      final item = books[i], book = item.book;
      final progress = book.readingPercentage.clamp(0.0, 1.0);
      final canDelete = !_busy && item.seconds > 0;
      void remove() => _delete(book, item.seconds, range);
      ActionPane actions() => ActionPane(
        motion: const StretchMotion(),
        children: [
          SlidableAction(
            onPressed: canDelete ? (_) => remove() : null,
            backgroundColor: colors.error,
            icon: Icons.delete_outline,
            label: l.commonDelete,
          ),
        ],
      );
      return Slidable(
        key: ValueKey('stats-book-${book.id}'),
        enabled: canDelete,
        startActionPane: actions(),
        endActionPane: actions(),
        child: InkWell(
          onTap: () => _open(book),
          borderRadius: BorderRadius.circular(10),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 11),
            child: LayoutBuilder(
              builder: (context, c) {
                final wide = c.maxWidth > 485;
                final time = _order == _Order.notes
                    ? l.statisticNotes(item.notes)
                    : _order == _Order.days
                    ? l.days(item.days)
                    : l.duration(item.seconds);
                return Row(
                  children: [
                    if (c.maxWidth > 355)
                      SizedBox(
                        width: 30,
                        child: Text(
                          '${i + 1}'.padLeft(2, '0'),
                          style: Theme.of(context).textTheme.labelLarge
                              ?.copyWith(
                                color: i < 3
                                    ? colors.primary
                                    : colors.onSurfaceVariant,
                              ),
                        ),
                      ),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(5),
                      child: BookCover(
                        book: book,
                        height: 64,
                        width: 45,
                        radius: 5,
                        cacheWidth: 120,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  book.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: Theme.of(context).textTheme.titleSmall
                                      ?.copyWith(fontWeight: FontWeight.w700),
                                ),
                              ),
                              const SizedBox(width: 6),
                              ConstrainedBox(
                                constraints: BoxConstraints(
                                  maxWidth: c.maxWidth * .34,
                                ),
                                child: FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: Text(
                                    time,
                                    style: Theme.of(context)
                                        .textTheme
                                        .titleSmall
                                        ?.copyWith(
                                          color: colors.primary,
                                          fontWeight: FontWeight.bold,
                                        ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Row(
                            children: [
                              if (wide) ...[
                                Expanded(child: StatCaption(book.author)),
                                const SizedBox(width: 8),
                              ],
                              Flexible(
                                flex: wide ? 2 : 1,
                                child: StatCaption(
                                  [
                                    if (_order != _Order.days)
                                      l.days(item.days),
                                    if (_order != _Order.notes)
                                      l.statisticNotes(item.notes),
                                    if (_order == _Order.notes ||
                                        _order == _Order.days)
                                      l.duration(item.seconds),
                                    if (wide && view.seconds > 0)
                                      l.stats(
                                        '时长占比 ${l.percent(item.seconds, view.seconds)}',
                                        '${l.percent(item.seconds, view.seconds)} of time',
                                      ),
                                  ].join('  ·  '),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 5),
                          Row(
                            children: [
                              Expanded(
                                child: LinearProgressIndicator(
                                  color: colors.primary,
                                  backgroundColor: colors.primary.withValues(
                                    alpha: .1,
                                  ),
                                  value: progress,
                                  minHeight: 5,
                                  borderRadius: BorderRadius.circular(20),
                                ),
                              ),
                              const SizedBox(width: 9),
                              StatCaption(
                                l.stats(
                                  '当前 ${(progress * 100).floor()}%',
                                  'Now ${(progress * 100).floor()}%',
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    if (canDelete)
                      PopupMenuButton<String>(
                        tooltip: MaterialLocalizations.of(context)
                            .moreButtonTooltip,
                        icon: const Icon(Icons.more_vert, size: 19),
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(minWidth: 120),
                        onSelected: (_) => remove(),
                        itemBuilder: (_) => [
                          PopupMenuItem(
                            value: 'remove',
                            child: Text(
                              l.timeRemove,
                              style: TextStyle(color: colors.error),
                            ),
                          ),
                        ],
                      ),
                  ],
                );
              },
            ),
          ),
        ),
      );
    }

    return StatsPanel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PanelHeading(
            l.stats('书籍排行', 'Book ranking'),
            action: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (view.books.isNotEmpty)
                  IconButton(
                    key: const ValueKey('stats-search'),
                    icon: Icon(_search ? Icons.close : Icons.search, size: 20),
                    tooltip: _search
                        ? l.commonCancel
                        : l.stats('搜索书名或作者', 'Search by title or author'),
                    onPressed: () => setState(() {
                      _search = !_search;
                      _query = '';
                      _page = 0;
                    }),
                  ),
                PopupMenuButton<_Order>(
                  key: const ValueKey('stats-order'),
                  initialValue: _order,
                  onSelected: (v) => setState(() {
                    _order = v;
                    _page = 0;
                  }),
                  itemBuilder: (_) => [
                    for (final item in order.entries)
                      CheckedPopupMenuItem(
                        key: ValueKey('stats-sort-${item.key.name}'),
                        value: item.key,
                        checked: _order == item.key,
                        child: Text(item.value),
                      ),
                  ],
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.sort, size: 18, color: colors.primary),
                        const SizedBox(width: 5),
                        Text(
                          order[_order]!,
                          style: TextStyle(color: colors.primary),
                        ),
                        Icon(
                          Icons.arrow_drop_down,
                          size: 18,
                          color: colors.primary,
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (view.booksRead > 0)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: StatCaption(
                l.stats(
                  '本期首次阅读 ${view.newBooks} 本  ·  续读 ${view.returningBooks} 本',
                  '${view.newBooks} first reads  ·  ${view.returningBooks} continued',
                ),
              ),
            ),
          if (_search)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: TextField(
                autofocus: true,
                key: const ValueKey('stats-search-input'),
                decoration: InputDecoration(
                  isDense: true,
                  border: const OutlineInputBorder(),
                  hintText: l.stats('搜索书名或作者', 'Search by title or author'),
                ),
                onChanged: (q) => setState(() {
                  _query = q.toLowerCase().trim();
                  _page = 0;
                }),
              ),
            ),
          if (trash.hasError)
            TextButton.icon(
              icon: const Icon(Icons.refresh),
              onPressed: () => ref.invalidate(readingTrashProvider),
              label: Text(l.timeChanged),
            ),
          if (trash.value?.isNotEmpty == true)
            ExpansionTile(
              title: Text(l.timeTrash),
              leading: const Icon(Icons.restore),
              tilePadding: EdgeInsets.zero,
              children: [
                for (final item in trash.value!)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(item['title']?.toString() ?? ''),
                    subtitle: Text(
                      "${item['first_day']} – ${item['last_day']}\n${l.duration(item['seconds'] as int)}",
                    ),
                    trailing: TextButton(
                      onPressed: _busy
                          ? null
                          : () => _run(() async {
                              await ReadingTrash.undo(
                                await readingTimeDao.database,
                                item['op'] as String,
                              );
                              return true;
                            }),
                      child: Text(l.commonUndo),
                    ),
                  ),
              ],
            ),
          if (books.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Text(
                _query.isNotEmpty
                    ? l.stats('没有符合条件的图书', 'No matching books')
                    : _order == _Order.notes
                    ? l.stats('没有新增标注的在架图书', 'No books with new annotations')
                    : l.stats(
                        '本期没有在架图书的阅读记录',
                        'No reading records for books on the shelf.',
                      ),
                style: TextStyle(color: colors.onSurfaceVariant),
              ),
            ),
          for (
            int i = page * _size;
            i < math.min(books.length, (page + 1) * _size);
            i++
          ) ...[
            if (i > page * _size)
              Divider(
                height: 1,
                color: colors.outlineVariant.withValues(alpha: .45),
              ),
            row(i),
          ],
          if (pages > 1)
            Row(
              children: [
                Expanded(
                  child: StatCaption(l.statisticBooksRead(books.length)),
                ),
                IconButton(
                  tooltip: MaterialLocalizations.of(context)
                      .previousPageTooltip,
                  onPressed: page > 0
                      ? () => setState(() => _page = page - 1)
                      : null,
                  icon: const Icon(Icons.chevron_left),
                ),
                Text('${page + 1} / $pages'),
                IconButton(
                  tooltip: MaterialLocalizations.of(context).nextPageTooltip,
                  onPressed: page + 1 < pages
                      ? () => setState(() => _page = page + 1)
                      : null,
                  icon: const Icon(Icons.chevron_right),
                ),
              ],
            ),
          if (view.unlisted > 0)
            StatCaption(
              l.stats(
                '总时长含已移出书架的图书 ${l.duration(view.unlisted)}，排行仅显示在架图书。',
                '${l.duration(view.unlisted)} from removed books is included in total time only.',
              ),
              maxLines: 3,
            ),
        ],
      ),
    );
  }
}
