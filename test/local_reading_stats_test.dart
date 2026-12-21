import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/dao/database.dart';
import 'package:anx_reader/enums/chart_mode.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/main.dart' show navigatorKey;
import 'package:anx_reader/providers/total_reading_time.dart';
import 'package:anx_reader/page/home_page/statistics_page.dart';
import 'package:anx_reader/providers/statistic_data.dart';
import 'package:anx_reader/service/reading/local_reading_stats.dart';
import 'package:anx_reader/service/reading/reading_statistics.dart';
import 'package:anx_reader/widgets/statistic/reading_breakdown.dart';
import 'package:anx_reader/widgets/statistic/reading_ranking.dart';
import 'package:anx_reader/widgets/statistic/reading_summary.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

late LocalReadingHistory sample;
late LocalReadingHistory empty;

class _Total extends TotalReadingTime {
  @override
  Future<int> build() async => sample.lifetimeSeconds;
}

class _Controller extends ReadingOverviewController {
  _Controller(this.history);
  final LocalReadingHistory history;
  @override
  Future<LocalReadingHistory> load() async => history;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Database db;
  final monday = DateTime(2026, 12, 21);
  setUpAll(() async {
    sqfliteFfiInit();
    db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    for (final sql in [
      createBookSQL,
      createReadingTimeSQL,
      createNoteSQL,
      createGroupSQL,
      'ALTER TABLE tb_notes ADD COLUMN reader_note TEXT',
      'ALTER TABLE tb_books ADD COLUMN group_id INTEGER',
    ]) {
      await db.execute(sql);
    }
    empty = await LocalReadingHistory.load(db, now: monday);
    await db.insert('tb_groups', {'id': 1, 'name': '历史'});
    for (final id in [1, 2, 3, 4]) {
      await db.insert('tb_books', {
        'id': id,
        'title': '测试图书 $id [很长很长的副标题]',
        'author': id == 1 ? '甲' : '乙',
        'cover_path': 'missing-$id.jpg',
        'file_path': 'book$id',
        'reading_percentage': [0, .98, .60, .1, .02][id],
        'group_id': id == 1 ? 1 : 0,
        'create_time': '2024-01-01',
        'update_time': '2026-12-17',
        'is_deleted': id == 3 ? 1 : 0,
      });
    }
    for (final (id, day, seconds) in [
      (1, '2024-02-29', 320),
      (1, '2026-11-29', 100),
      (1, '2026-12-17T12:01:00', 120),
      (1, '2026-12-17', 60),
      (2, '2026-12-19', 180),
      (1, '2026-12-19', 60),
      (2, '2026-12-20', 200),
      (3, '2026-12-20', 40),
      (1, '2026-12-21', 0),
      (2, '2026-12-22', 9999),
    ]) {
      await db.insert('tb_reading_time', {
        'book_id': id,
        'date': day,
        'reading_time': seconds,
      });
    }
    for (final (id, day, type, thought) in [
      (1, '17', 'highlight', 'note'),
      (1, '17', 'underline', ' '),
      (2, '18', 'bookmark', null),
      (2, '19', 'highlight', 'thought'),
    ]) {
      await db.insert('tb_notes', {
        'book_id': id,
        'create_time': '2026-12-${day}T12:45:00',
        'type': type,
        'reader_note': thought,
      });
    }
    sample = await LocalReadingHistory.load(db, now: monday);
  });
  tearDownAll(() => db.close());
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await Prefs().initPrefs();
  });

  test(
    'first open shows the nearest active period and counts elapsed days only',
    () {
      expect(sample.initialMode, ChartMode.month);
      final m = sample.view(ChartMode.month, monday);
      expect(
        (m.seconds, m.activeDays, m.span, m.perDay, m.average),
        (660, 3, 21, 31, 220),
      );
      expect(
        (m.previous, m.streak, m.best, m.peakTime, m.goalDays(4)),
        (100, 2, 2, 240, 2),
      );
      expect(m.chart.readingTime.length, 31);
      expect(m.chart.readingTime[16], 180);
      expect(m.chart.readingTime[21], 0);
      expect(m.weekEnd, 480);
      expect((m.newBooks, m.returningBooks), (1, 1));
      expect(m.peak, DateTime.utc(2026, 12, 19));
      expect(
        (m.booksRead, m.books.first.book.id, m.books.first.days, m.unlisted),
        (2, 2, 2, 40),
      );
      expect(m.shares(authors: true).first, (
        name: '乙',
        seconds: 380,
        books: 1,
      ));
      expect(m.shares(authors: false).last, (
        name: '历史',
        seconds: 240,
        books: 1,
      ));
      expect(
        (sample.shelfSize, sample.finished, sample.inProgress, sample.unread),
        (3, 1, 1, 1),
      );
      expect(sample.lifetimeSeconds, 1080);
    },
  );
  test('mark counts are independent of time and selected day does not truncate chart', () {
    final m = sample.view(ChartMode.month, monday);
    expect(
      (
        m.notes,
        m.highlights,
        m.underlines,
        m.bookmarks,
        m.thoughts,
        m.annotatedBooks,
      ),
      (4, 2, 1, 1, 2, 2),
    );
    expect(m.noteSeries[16], 2);
    final selected = sample.view(
      ChartMode.month,
      DateTime(2026, 12, 18),
      single: true,
    );
    expect(
      (selected.seconds, selected.notes, selected.booksRead, selected.span),
      (0, 1, 0, 1),
    );
    expect(selected.books.single.notes, 1);
    expect(selected.chart.readingTime, m.chart.readingTime);
    expect(selected.previous, 180);
    final period = StatisticsPeriod.fromChart(selected.chart, now: monday);
    expect((period.start, period.end), ('2026-12-18', '2026-12-18'));
    expect(Prefs().aiPrivacy.allowed, isEmpty);
  });
  test('day, week, leap year, all time and quiet periods have consistent boundaries', () {
    final week = sample.view(ChartMode.week, DateTime(2026, 12, 19));
    expect(week.chart.readingTime, [0, 0, 0, 180, 0, 240, 240]);
    expect(week.span, 7);
    expect(
      sample.view(ChartMode.month, DateTime(2024, 2)).chart.readingTime.last,
      320,
    );
    expect(sample.view(ChartMode.year, monday).chart.readingTime.last, 660);
    expect(sample.view(ChartMode.heatmap, monday).previous, isNull);
    expect(sample.view(ChartMode.heatmap, monday).seconds, 1080);
    final now = sample.view(ChartMode.week, monday);
    expect(
      (now.seconds, now.activeDays, now.span, now.previous),
      (0, 0, 1, 240),
    );
    for (final mode in ChartMode.values) {
      final blank = empty.view(mode, monday);
      expect(
        (
          blank.seconds,
          blank.best,
          blank.streak,
          blank.average,
          blank.peakTime,
        ),
        (0, 0, 0, 0, 0),
      );
      expect(blank.books, isEmpty);
    }
  });

  Future<void> open(
    WidgetTester tester,
    LocalReadingHistory history,
    Size size, {
    double scale = 1,
    Locale locale = const Locale('zh'),
  }) async {
    await tester.runAsync(() => L10n.delegate.load(locale));
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          readingOverviewProvider.overrideWith(() => _Controller(history)),
          totalReadingTimeProvider.overrideWith(_Total.new),
          readingTrashProvider.overrideWith((ref) async => []),
        ],
        child: MaterialApp(
          locale: locale,
          navigatorKey: navigatorKey,
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(scale)),
              child: const StatisticPage(),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder f) async {
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await tester.pumpAndSettle();
  }

  Finder by(String value) => find.byKey(ValueKey(value));
  testWidgets(
    'preserves saved tiles, edit controls and period selection across views',
    (tester) async {
      await Prefs().prefs.setStringList('statisticsDashboardTiles', [
        'periodSummary',
      ]);
      await open(tester, sample, const Size(1200, 780));
      await tap(tester, find.text('自选卡片'));
      await tap(tester, by('stats-edit-cards'));
      expect(find.byIcon(Icons.save_outlined), findsOneWidget);
      await tap(tester, find.byIcon(Icons.save_outlined));
      await tap(tester, find.text('返回概览'));
      expect(find.text('11 分钟'), findsWidgets);
      expect(Prefs().prefs.getStringList('statisticsDashboardTiles'), [
        'periodSummary',
      ]);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'small font-scaled phone shows English labels and marks without overflow',
    (tester) async {
      await open(
        tester,
        sample,
        const Size(320, 660),
        scale: 1.25,
        locale: const Locale('en'),
      );
      expect(find.text('Reading statistics'), findsOneWidget);
      await tap(tester, find.text('Notes').first);
      expect(by('stats-bar-16'), findsOneWidget);
      await tap(tester, by('stats-bar-16'));
      expect(by('stats-clear-day'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('wide screen, bars, matching single day and ranking controls', (
    tester,
  ) async {
    await open(tester, sample, const Size(1550, 1020));
    expect(find.text('阅读统计'), findsOneWidget);
    expect(find.text('11 分钟'), findsWidgets);
    expect(find.byType(ReadingHabits), findsOneWidget);
    expect(find.byType(ReadingRanking), findsOneWidget);
    expect(find.byType(ReadingBreakdown), findsOneWidget);
    await tap(tester, by('stats-bar-16'));
    expect(by('stats-clear-day'), findsOneWidget);
    expect(by('stats-book-1'), findsOneWidget);
    expect(by('stats-book-2'), findsNothing);
    await tap(tester, by('stats-clear-day'));
    expect(by('stats-book-2'), findsOneWidget);
    await tap(tester, by('stats-search'));
    await tester.enterText(by('stats-search-input'), '甲');
    await tester.pumpAndSettle();
    expect(by('stats-book-2'), findsNothing);
    await tap(tester, by('stats-search'));
    await tap(tester, by('stats-order'));
    await tap(tester, by('stats-sort-progress'));
    expect(
      tester.getTopLeft(by('stats-book-1')).dy,
      lessThan(tester.getTopLeft(by('stats-book-2')).dy),
    );
    await tap(tester, find.text('分组'));
    expect(find.text('历史'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'narrow screen day target, empty week, year drill-down and calendar',
    (tester) async {
      await open(tester, sample, const Size(340, 700));
      await tap(tester, by('stats-goal'));
      await tester.enterText(by('stats-goal-input'), '4');
      await tester.pumpAndSettle();
      await tap(tester, by('stats-goal-save'));
      expect(Prefs().readingGoalMinutes, 4);
      expect(find.text('目标达标天数'), findsOneWidget);
      await tap(tester, find.text('周'));
      expect(find.text('这段时间没有阅读记录'), findsOneWidget);
      await tap(tester, find.text('查看最近记录'));
      expect(by('stats-bar-6'), findsOneWidget);
      await tap(tester, find.text('年'));
      await tap(tester, by('stats-bar-11'));
      expect(by('stats-bar-30'), findsOneWidget);
      await tap(tester, find.text('全部'));
      expect(by('stats-day-12-20'), findsOneWidget);
      await tap(tester, by('stats-day-12-20'));
      expect(by('stats-clear-day'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'empty library at large font has no divide by zero or clipped controls',
    (tester) async {
      await open(tester, empty, const Size(320, 700), scale: 1.25);
      expect(find.text('这段时间没有阅读记录'), findsOneWidget);
      await tester.drag(
        find.byType(SingleChildScrollView).first,
        const Offset(0, -1150),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('NaN'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
