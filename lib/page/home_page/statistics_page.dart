import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/dao/book.dart';
import 'package:anx_reader/dao/reading_time.dart';
import 'package:anx_reader/enums/chart_mode.dart';
import 'package:anx_reader/enums/hint_key.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/models/book.dart';
import 'package:anx_reader/page/book_detail.dart';
import 'package:anx_reader/providers/statistic_data.dart';
import 'package:anx_reader/utils/date/convert_seconds.dart';
import 'package:anx_reader/utils/date/week_of_year.dart';
import 'package:anx_reader/widgets/bookshelf/book_cover.dart';
import 'package:anx_reader/widgets/common/container/filled_container.dart';

import '../../dao/reading_time_edits.dart';
import '../../service/vault/session.dart';
import '../../providers/heatmap_data.dart';
import '../../providers/last_read_book_provider.dart';
import '../../providers/reading_streak_provider.dart';
import '../../providers/reading_duration_trend_provider.dart';
import '../../providers/total_reading_time.dart';

import 'package:anx_reader/widgets/hint/hint_banner.dart';
import 'package:anx_reader/widgets/statistic/statistic_card.dart';
import 'package:anx_reader/widgets/statistic/statistics_dashboard_title.dart';
import 'package:anx_reader/widgets/statistic/statistics_dashboard.dart';
import 'package:anx_reader/widgets/tips/statistic_tips.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_slidable/flutter_slidable.dart';

class StatisticPage extends StatefulWidget {
  const StatisticPage({super.key, this.controller});

  final ScrollController? controller;

  @override
  State<StatisticPage> createState() => _StatisticPageState();
}

class _StatisticPageState extends State<StatisticPage> {
  late final ScrollController _scrollController =
      widget.controller ?? ScrollController();

  @override
  void dispose() {
    if (widget.controller == null) _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      // appBar: AppBar(
      //   title: Text(context.navBarStatistics),
      // ),
      body: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Column(
            children: [
              StatisticsDashboardTitle(),
              Expanded(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    if (constraints.maxWidth > 600) {
                      return Row(
                        children: [
                          Expanded(
                            child: SingleChildScrollView(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  StatisticsDashboard(),
                                  const StatisticCard(),
                                ],
                              ),
                            ),
                          ),
                          const SizedBox(width: 20),
                          Expanded(
                            child: ListView(
                              controller: _scrollController,
                              children: const [DateBooks()],
                            ),
                          ),
                        ],
                      );
                    } else {
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: ListView(
                              padding: const EdgeInsets.only(bottom: 80),
                              controller: _scrollController,
                              children: const [
                                StatisticsDashboard(),
                                StatisticCard(),
                                SizedBox(height: 20),
                                DateBooks(),
                              ],
                            ),
                          ),
                        ],
                      );
                    }
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class DateBooks extends ConsumerStatefulWidget {
  const DateBooks({super.key});

  @override
  ConsumerState<DateBooks> createState() => _DateBooksState();
}

class _DateBooksState extends ConsumerState<DateBooks> {
  TextStyle get titleStyle => TextStyle(
    fontSize: 30,
    fontFamily: Prefs().displayFont,
    fontWeight: FontWeight.bold,
    overflow: TextOverflow.ellipsis,
  );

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
        ref.read(statisticDataProvider.notifier).refreshPeriod();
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
        '${book.title}\n$label\n${days.first} – ${days.last}  ·  ${l.statisticDaysOfReading(days.length)}\n${convertSeconds(seconds)}\n\n${l.timeNotice}';
    if (!await _confirm(l.timeRemove, info) || !mounted) return false;
    if (range.start == null &&
        (!await _confirm(l.timeAllConfirm, book.title) || !mounted)) {
      return false;
    }
    await edit.commit(db);
    return true;
  });

  @override
  Widget build(BuildContext context) {
    final statisticData = ref.watch(statisticDataProvider);
    final trash = ref.watch(readingTrashProvider);
    final l = L10n.of(context);
    return statisticData.when(
      data: (data) {
        final title = data.isSelectingDay
            ? data.date.toString().substring(0, 10)
            : data.mode == ChartMode.week
            ? weekOfYear(data.date)
            : data.mode == ChartMode.month
            ? '${data.date.year}.${data.date.month}'
            : data.mode == ChartMode.year
            ? data.date.year.toString()
            : L10n.of(context).statisticAllTime;

        final books = data.bookReadingTime;
        final range = TimePeriod.forView(
          data.date,
          data.mode,
          data.isSelectingDay,
        );
        return Column(
          children: [
            Padding(
              padding: const EdgeInsets.only(left: 10, top: 10, right: 10),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [Expanded(child: Text(title, style: titleStyle))],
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
                children: [
                  for (final item in trash.value!)
                    ListTile(
                      title: Text(item['title']?.toString() ?? ''),
                      subtitle: Text(
                        "${item['first_day']} – ${item['last_day']}\n${convertSeconds(item['seconds'] as int)}",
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
              const Padding(
                padding: EdgeInsets.only(top: 50),
                child: StatisticsTips(),
              )
            else
              Column(
                children: [
                  HintBanner(
                    icon: const Icon(Icons.swipe_left),
                    hintKey: HintKey.statisticsSwipeToDelete,
                    margin: const EdgeInsets.only(bottom: 10),
                    child: Text(L10n.of(context).statisticsSwipeToDeleteHint),
                  ),
                  ...books.map((bookMap) {
                    final book = bookMap.keys.first;
                    final readingTime = bookMap.values.first;
                    ActionPane actions() => ActionPane(
                      motion: const StretchMotion(),
                      children: [
                        SlidableAction(
                          onPressed: _busy
                              ? null
                              : (_) => _delete(book, readingTime, range),
                          backgroundColor: Theme.of(context).colorScheme.error,
                          icon: Icons.delete_outline,
                          label: l.commonDelete,
                        ),
                      ],
                    );
                    return Slidable(
                      key: ValueKey(book.id),
                      startActionPane: actions(),
                      endActionPane: actions(),
                      child: BookStatisticItem(
                        bookId: book.id,
                        readingTime: readingTime,
                      ),
                    );
                  }),
                ],
              ),
          ],
        );
      },
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (error, stack) => Center(child: Text('Error: $error')),
    );
  }
}

class BookStatisticItem extends StatelessWidget {
  const BookStatisticItem({
    super.key,
    required this.bookId,
    required this.readingTime,
  });

  final int bookId;
  final int readingTime;
  TextStyle get bookTitleStyle => TextStyle(
    fontSize: 20,
    fontFamily: Prefs().displayFont,
    fontWeight: FontWeight.bold,
    overflow: TextOverflow.ellipsis,
  );
  final TextStyle bookAuthorStyle = const TextStyle(
    fontSize: 12,
    color: Colors.grey,
    overflow: TextOverflow.ellipsis,
  );
  final TextStyle bookReadingTimeStyle = const TextStyle(
    fontSize: 18,
    fontWeight: FontWeight.bold,
  );

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Book>(
      future: bookDao.selectBookById(bookId),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.done) {
          return GestureDetector(
            onTap: () {
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (context) => BookDetail(book: snapshot.data!),
                ),
              );
            },
            child: FilledContainer(
              margin: const EdgeInsets.only(bottom: 10),
              padding: const EdgeInsets.all(8.0),
              child: Row(
                children: [
                  Hero(
                    tag: snapshot.data!.coverFullPath,
                    child: BookCover(
                      book: snapshot.data!,
                      height: 130,
                      width: 90,
                      radius: 20,
                    ),
                  ),
                  const SizedBox(width: 15),
                  Flexible(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(snapshot.data!.title, style: bookTitleStyle),
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Expanded(
                              flex: 3,
                              child: Text(
                                snapshot.data!.author,
                                style: bookAuthorStyle,
                              ),
                            ),
                            Text(
                              // getReadingTime(context),
                              convertSeconds(readingTime),
                              textAlign: TextAlign.end,
                              style: bookReadingTimeStyle,
                            ),
                          ],
                        ),
                        const SizedBox(height: 20),
                        Row(
                          children: [
                            Expanded(
                              child: LinearProgressIndicator(
                                value: snapshot.data!.readingPercentage,
                                backgroundColor: Colors.grey[300],
                                valueColor: AlwaysStoppedAnimation<Color>(
                                  Theme.of(context).colorScheme.primary,
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Text(
                              '${(snapshot.data!.readingPercentage * 100).toInt()} %',
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
        } else {
          return const CircularProgressIndicator();
        }
      },
    );
  }
}
