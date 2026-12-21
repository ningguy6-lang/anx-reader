import 'dart:math' as math;

import 'package:anx_reader/dao/reading_time_edits.dart';
import 'package:anx_reader/enums/chart_mode.dart';
import 'package:anx_reader/models/book.dart';
import 'package:anx_reader/models/statistic_data_model.dart';
import 'package:sqflite/sqflite.dart';

/// Civil days only. UTC arithmetic avoids DST shifting a local calendar date.
DateTime readingDay(DateTime d) => DateTime.utc(d.year, d.month, d.day);

typedef ReadingDay = ({int seconds, int notes});
typedef BookActivity = ({Book book, int seconds, int days, int notes});
typedef ReadingShare = ({String name, int seconds, int books});
typedef _Entry = ({
  DateTime day,
  int id,
  int seconds,
  int notes,
  int highlights,
  int underlines,
  int bookmarks,
  int thoughts,
});

/// Local statistics never serve as a model payload. AI analysis runs its own
/// restricted queries in reading_statistics.dart, including for "all time".
class LocalReadingHistory {
  LocalReadingHistory._(this.today, this._entries, this._books, this._groups);
  final DateTime today;
  final List<_Entry> _entries;
  final Map<int, Book> _books;
  final Map<int, String> _groups;

  DateTime get first => _entries.firstOrNull?.day ?? today;
  late final DateTime? lastRead = _entries.reversed
      .where((e) => e.seconds > 0)
      .firstOrNull
      ?.day;
  late final DateTime? lastNote = _entries.reversed
      .where((e) => e.notes > 0)
      .firstOrNull
      ?.day;
  late final Map<int, DateTime> _firstRead = {
    for (final entry in _entries.reversed)
      if (entry.seconds > 0) entry.id: entry.day,
  };
  late final int lifetimeSeconds = _entries.fold<int>(
    0,
    (s, e) => s + e.seconds,
  );
  late final int finished = _books.values
      .where((b) => b.readingPercentage >= .98)
      .length;
  late final int unread = _books.values
      .where((b) => b.readingPercentage <= .02)
      .length;
  int get inProgress => shelfSize - finished - unread;
  int get shelfSize => _books.length;

  // Keep the current week if it has records. On a quiet Monday, start with
  // the shortest wider period that actually shows the latest activity.
  ChartMode get initialMode {
    final day = lastRead ?? lastNote;
    if (day == null || today.difference(day).inDays < today.weekday) {
      return ChartMode.week;
    }
    if (day.year != today.year) return ChartMode.heatmap;
    return day.month == today.month ? ChartMode.month : ChartMode.year;
  }

  static Future<LocalReadingHistory> load(Database db, {DateTime? now}) {
    final today = readingDay(now ?? DateTime.now());
    final key = TimePeriod.day(today);
    return db.transaction((tx) async {
      final books = <int, Book>{};
      final groups = <int, String>{};
      // Read only the fields needed by the compact list. Book details are
      // loaded on demand, never in a FutureBuilder for every visible row.
      for (final row in await tx.rawQuery('''
        SELECT b.id, b.title, b.author, b.cover_path, b.file_path,
               b.reading_percentage, b.group_id, b.create_time, b.update_time,
               g.name AS group_name
        FROM tb_books b LEFT JOIN tb_groups g ON b.group_id=g.id AND g.is_deleted=0
        WHERE b.is_deleted=0
      ''')) {
        final book = Book.fromDb(row);
        books[book.id] = book;
        groups[book.groupId] = (row['group_name'] as String? ?? '').trim();
      }
      // Aggregate independently before combining. Joining notes to time
      // records by book would multiply both totals. Never load note text.
      final rows = await tx.rawQuery(
        '''
        SELECT DATE(date) AS day, book_id, SUM(reading_time) AS seconds,
          0 AS notes, 0 AS highlights, 0 AS underlines, 0 AS bookmarks, 0 AS thoughts
        FROM tb_reading_time
        WHERE reading_time > 0 AND DATE(date) <= ?
        GROUP BY day, book_id
        UNION ALL
        SELECT substr(create_time,1,10) AS day, book_id, 0, COUNT(*),
          SUM(type='highlight'), SUM(type='underline'), SUM(type='bookmark'),
          SUM(trim(coalesce(reader_note,'')) <> '')
        FROM tb_notes
        WHERE substr(create_time,1,10) <= ?
        GROUP BY day, book_id
        ORDER BY day, book_id
      ''',
        [key, key],
      );
      int value(Map<String, Object?> row, String key) =>
          (row[key] as num?)?.toInt() ?? 0;
      final entries = <_Entry>[];
      for (final row in rows) {
        final date = DateTime.tryParse(row['day'].toString());
        if (date == null || TimePeriod.day(date) != row['day']) continue;
        entries.add((
          day: readingDay(date),
          id: value(row, 'book_id'),
          seconds: value(row, 'seconds'),
          notes: value(row, 'notes'),
          highlights: value(row, 'highlights'),
          underlines: value(row, 'underlines'),
          bookmarks: value(row, 'bookmarks'),
          thoughts: value(row, 'thoughts'),
        ));
      }
      return LocalReadingHistory._(today, entries, books, groups);
    });
  }

  ReadingOverview view(ChartMode mode, DateTime date, {bool single = false}) {
    final selected = readingDay(date);
    final frame = TimePeriod.forView(selected, mode, false);
    final firstDay = frame.start == null
        ? first
        : readingDay(DateTime.parse(frame.start!));
    final lastDay = frame.end == null
        ? today
        : readingDay(DateTime.parse(frame.end!));
    final start = single ? selected : firstDay;
    final end = single ? selected : (lastDay.isAfter(today) ? today : lastDay);
    final span = math.max(1, end.difference(start).inDays + 1);
    final compare = mode != ChartMode.heatmap || single;
    final previousStart = start.subtract(Duration(days: span));
    final series = <DateTime, ReadingDay>{};
    final activities = <int, BookActivity>{};
    int total = 0, previous = 0, notes = 0, previousNotes = 0;
    int highlights = 0,
        underlines = 0,
        bookmarks = 0,
        thoughts = 0,
        unlisted = 0;
    final begin = compare && previousStart.isBefore(firstDay)
        ? previousStart
        : firstDay;
    for (final e in _entries.reversed) {
      if (e.day.isBefore(begin)) break;
      if (e.day.isAfter(lastDay)) continue;
      if (!e.day.isBefore(firstDay)) {
        final old = series[e.day];
        series[e.day] = (
          seconds: (old?.seconds ?? 0) + e.seconds,
          notes: (old?.notes ?? 0) + e.notes,
        );
      }
      if (e.day.isBefore(start)) {
        if (compare && !e.day.isBefore(previousStart)) {
          previous += e.seconds;
          previousNotes += e.notes;
        }
        continue;
      }
      if (e.day.isAfter(end)) continue;
      total += e.seconds;
      notes += e.notes;
      highlights += e.highlights;
      underlines += e.underlines;
      bookmarks += e.bookmarks;
      thoughts += e.thoughts;
      final book = _books[e.id];
      if (book == null) {
        unlisted += e.seconds;
        continue;
      }
      final old = activities[e.id];
      activities[e.id] = (
        book: book,
        seconds: (old?.seconds ?? 0) + e.seconds,
        days: (old?.days ?? 0) + (e.seconds > 0 ? 1 : 0),
        notes: (old?.notes ?? 0) + e.notes,
      );
    }
    final books = activities.values.toList()
      ..sort((a, b) {
        final time = b.seconds.compareTo(a.seconds);
        return time != 0 ? time : a.book.id.compareTo(b.book.id);
      });
    final days = <DateTime, int>{};
    final weekdays = List.filled(7, 0);
    final size = switch (mode) {
      ChartMode.week => 7,
      ChartMode.month => lastDay.day,
      ChartMode.year => 12,
      ChartMode.heatmap => 0,
    };
    final times = List.filled(size, 0), counts = List.filled(size, 0);
    DateTime? prev, peak;
    int best = 0, run = 0;
    // The scan above starts at the latest day. Streaks and ties use
    // chronological order so the first peak wins.
    for (final entry in series.entries.toList().reversed) {
      final day = entry.key, value = entry.value;
      if (size > 0) {
        final index = switch (mode) {
          ChartMode.week => day.weekday - 1,
          ChartMode.year => day.month - 1,
          _ => day.day - 1,
        };
        times[index] += value.seconds;
        counts[index] += value.notes;
      }
      if (value.seconds == 0 || day.isBefore(start) || day.isAfter(end)) {
        continue;
      }
      days[day] = value.seconds;
      weekdays[day.weekday - 1] += value.seconds;
      if (peak == null || value.seconds > days[peak]!) peak = day;
      run = prev != null && day.difference(prev).inDays == 1 ? run + 1 : 1;
      best = math.max(best, run);
      prev = day;
    }
    if (prev == null || end.difference(prev).inDays > (end == today ? 1 : 0)) {
      run = 0;
    }
    final chart = StatisticDataModel(
      mode: mode,
      isSelectingDay: single,
      date: selected,
      readingTime: times,
      xLabels: List.generate(size, (i) => (i + 1).toString()),
      bookReadingTime: [
        for (final b in books)
          if (b.seconds > 0) {b.book: b.seconds},
      ],
    );
    return ReadingOverview._(
      history: this,
      chart: chart,
      frameStart: firstDay,
      frameEnd: lastDay,
      start: start,
      end: end,
      span: span,
      previous: compare ? previous : null,
      previousNotes: compare ? previousNotes : null,
      series: series,
      days: days,
      books: books,
      weekdays: weekdays,
      noteSeries: counts,
      seconds: total,
      unlisted: unlisted,
      peak: peak,
      best: best,
      streak: run,
      notes: notes,
      highlights: highlights,
      underlines: underlines,
      bookmarks: bookmarks,
      thoughts: thoughts,
    );
  }
}

class ReadingOverview {
  ReadingOverview._({
    required this.history,
    required this.chart,
    required this.frameStart,
    required this.frameEnd,
    required this.start,
    required this.end,
    required this.span,
    required this.previous,
    required this.previousNotes,
    required this.days,
    required this.series,
    required this.books,
    required this.weekdays,
    required this.noteSeries,
    required this.seconds,
    required this.unlisted,
    required this.peak,
    required this.best,
    required this.streak,
    required this.notes,
    required this.highlights,
    required this.underlines,
    required this.bookmarks,
    required this.thoughts,
  });
  final LocalReadingHistory history;
  final StatisticDataModel chart;
  final DateTime frameStart, frameEnd, start, end;
  final DateTime? peak;
  final int? previous, previousNotes;
  final int span,
      seconds,
      unlisted,
      best,
      streak,
      notes,
      highlights,
      underlines,
      bookmarks,
      thoughts;
  final List<BookActivity> books;
  final Map<DateTime, ReadingDay> series;
  final Map<DateTime, int> days;
  final List<int> weekdays, noteSeries;
  int get activeDays => days.length;
  int get average => activeDays == 0 ? 0 : (seconds / activeDays).round();
  int get perDay => (seconds / span).round();
  int get peakTime => days[peak] ?? 0;
  int get weekEnd => weekdays[5] + weekdays[6];
  int get booksRead => chart.bookReadingTime.length;
  late final int newBooks = books
      .where(
        (b) => b.seconds > 0 && !history._firstRead[b.book.id]!.isBefore(start),
      )
      .length;
  int get returningBooks => booksRead - newBooks;
  int get annotatedBooks => books.where((b) => b.notes > 0).length;
  int goalDays(int minutes) =>
      minutes > 0 ? days.values.where((s) => s >= 60 * minutes).length : 0;

  List<ReadingShare> shares({required bool authors}) {
    final values = <String, ReadingShare>{};
    for (final b in books) {
      if (b.seconds <= 0) continue;
      final name = authors
          ? b.book.author.trim()
          : history._groups[b.book.groupId] ?? '';
      final old = values[name];
      values[name] = (
        name: name,
        seconds: (old?.seconds ?? 0) + b.seconds,
        books: (old?.books ?? 0) + 1,
      );
    }
    return values.values.toList()
      ..sort((a, b) => b.seconds.compareTo(a.seconds));
  }
}
