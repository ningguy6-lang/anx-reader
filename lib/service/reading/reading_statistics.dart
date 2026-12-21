import 'dart:convert';

import 'package:anx_reader/enums/chart_mode.dart';
import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/dao/book_id_filter.dart';
import 'package:anx_reader/service/ai/book_filter.dart';
import 'package:anx_reader/service/ai/privacy.dart';
import 'package:anx_reader/models/statistic_data_model.dart';
import 'package:sqflite/sqflite.dart';

String _day(DateTime date) => date.toIso8601String().substring(0, 10);

/// Calendar dates in tb_reading_time are local day keys. Do calendar
/// arithmetic in UTC to avoid adding or losing a day at DST boundaries.
class StatisticsPeriod {
  const StatisticsPeriod._(this.kind, this.start, this.end);
  final String kind;
  final String? start;
  final String end;

  factory StatisticsPeriod.fromChart(StatisticDataModel data, {DateTime? now}) {
    final date = data.date;
    final day = DateTime.utc(date.year, date.month, date.day);
    final today = _day(now ?? DateTime.now());
    if (data.isSelectingDay) {
      return StatisticsPeriod._('单日', _day(day), _day(day));
    }
    final monday = day.subtract(Duration(days: day.weekday - 1));
    final (kind, start, end) = switch (data.mode) {
      ChartMode.week => ('周', monday, monday.add(const Duration(days: 6))),
      ChartMode.month => (
        '月',
        DateTime.utc(day.year, day.month),
        DateTime.utc(day.year, day.month + 1, 0),
      ),
      ChartMode.year => (
        '年',
        DateTime.utc(day.year),
        DateTime.utc(day.year, 12, 31),
      ),
      ChartMode.heatmap => ('全部', null, null),
    };
    final last = end == null ? today : _day(end);
    return StatisticsPeriod._(
      kind,
      start == null ? null : _day(start),
      last.compareTo(today) > 0 ? today : last,
    );
  }
}

typedef ReadingBookSummary = ({String title, int seconds, int? percent});

/// A read-only snapshot. Neither note text nor a Book model is loaded here.
class ReadingStatistics {
  const ReadingStatistics._(
    this._privacy,
    this.period,
    this.range,
    this.seconds,
    this.days,
    this.bookCount,
    this.notes,
    this.streak,
    this._distribution,
    this._books,
  );

  final AiPrivacy _privacy;

  // A cached all-books preview cannot be reused after a list is restricted.
  bool compatible(AiPrivacy value) {
    for (final data in [AiData.readingInfo, AiData.notes]) {
      final before = _privacy.rule(data), after = value.rule(data);
      if ((before.filtered || after.filtered) && !identical(before, after)) {
        return false;
      }
    }
    return true;
  }

  final StatisticsPeriod period;
  final String range;
  final int seconds, days, bookCount, notes, streak;
  final Map<String, int> _distribution;
  final List<ReadingBookSummary> _books;

  int get listedBooks => _books.length;
  String get interval => switch (_distribution.keys.firstOrNull?.length) {
    4 => '年',
    7 => '月',
    _ => '日',
  };

  static Future<ReadingStatistics> load(Database db, StatisticsPeriod period) =>
      db.transaction((tx) async {
        final privacy = Prefs().aiPrivacy;
        final scope = AiBookFilter(tx, privacy);
        final readingIds = await scope.ids(AiData.readingInfo);
        final noteIds = await scope.ids(AiData.notes);
        final limits = [period.start ?? '0001-01-01', period.end];
        final filter =
            'DATE(r.date) BETWEEN ? AND ? AND r.reading_time > 0 '
            'AND ${bookIdFilter(readingIds, column: "r.book_id")}';
        final notesFilter =
            '${bookIdFilter(noteIds, column: "n.book_id")} '
            'AND ${bookIdFilter(readingIds, column: "n.book_id")}';
        final daily = await tx.rawQuery('''
        SELECT DATE(r.date) AS day, SUM(r.reading_time) AS seconds
        FROM tb_reading_time r WHERE $filter
        GROUP BY day ORDER BY day
      ''', limits);
        final start =
            period.start ??
            (daily.firstOrNull?['day'] as String?) ??
            period.end;
        final range = start == period.end ? start : '$start 至 ${period.end}';
        final counts = await tx.rawQuery(
          '''
        SELECT COUNT(DISTINCT r.book_id) AS books,
          (SELECT COUNT(*) FROM tb_notes n
           WHERE substr(n.create_time, 1, 10) BETWEEN ? AND ? AND $notesFilter) AS notes
        FROM tb_reading_time r WHERE $filter
      ''',
          [start, period.end, ...limits],
        );
        final top = await tx.rawQuery('''
        SELECT substr(b.title, 1, 96) AS title, b.reading_percentage AS progress,
               SUM(r.reading_time) AS seconds
        FROM tb_reading_time r JOIN tb_books b ON b.id = r.book_id
        WHERE $filter AND b.is_deleted = 0
        GROUP BY b.id ORDER BY seconds DESC, b.id LIMIT 10
      ''', limits);
        final books = <ReadingBookSummary>[];
        for (final row in top) {
          final value = row['progress'] as num?;
          books.add((
            title: row['title'] as String? ?? '未命名',
            seconds: row['seconds'] as int,
            percent: value == null ? null : (value.clamp(0, 1) * 100).floor(),
          ));
        }

        // Bound the payload even for a library with many years of records.
        final width = switch (period.kind) {
          '全部' =>
            int.parse(period.end.substring(0, 4)) -
                        int.parse(start.substring(0, 4)) >=
                    10
                ? 4
                : 7,
          '年' => 7,
          _ => 10,
        };
        final distribution = <String, int>{};
        var seconds = 0, streak = 0, current = 0;
        DateTime? previous;
        for (final row in daily) {
          final day = row['day'] as String;
          final date = DateTime.parse('${day}T00:00:00Z');
          current = previous != null && date.difference(previous).inDays == 1
              ? current + 1
              : 1;
          if (current > streak) streak = current;
          previous = date;
          final amount = row['seconds'] as int;
          seconds += amount;
          final key = day.substring(0, width);
          distribution[key] = (distribution[key] ?? 0) + amount;
        }
        return ReadingStatistics._(
          privacy,
          period,
          range,
          seconds,
          daily.length,
          counts.single['books'] as int,
          counts.single['notes'] as int,
          streak,
          distribution,
          books,
        );
      });

  String payload({required bool includeBooks, bool includeNotes = false}) =>
      const JsonEncoder.withIndent('  ').convert({
        '日期范围': range,
        '阅读总秒数': seconds,
        '有阅读记录的天数': days,
        '阅读日平均秒数': days == 0 ? 0 : (seconds / days).round(),
        '最长连续阅读天数': streak,
        '读过的书籍数': bookCount,
        if (includeNotes) '新增笔记和标注条数': notes,
        '按$interval统计的阅读秒数（仅列有阅读记录的时段）': _distribution,
        if (includeBooks)
          '在架书籍按本期时长排名（最多10本）': [
            for (final book in _books)
              {
                '书名': book.title,
                '本期阅读秒数': book.seconds,
                if (book.percent != null) '当前进度百分比': book.percent,
              },
          ],
      });
}
