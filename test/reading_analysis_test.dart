import 'dart:async';
import 'dart:convert';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/dao/database.dart';
import 'package:anx_reader/enums/ai_prompts.dart';
import 'package:anx_reader/enums/chart_mode.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/models/statistic_data_model.dart';
import 'package:anx_reader/providers/ai_providers.dart';
import 'package:anx_reader/providers/statistic_data.dart';
import 'package:anx_reader/providers/total_reading_time.dart';
import 'package:anx_reader/service/ai/reading_analysis.dart';
import 'package:anx_reader/service/ai/privacy.dart';
import 'package:anx_reader/service/reading/reading_statistics.dart';
import 'package:anx_reader/widgets/markdown/styled_markdown.dart';
import 'package:anx_reader/widgets/statistic/reading_analysis_dialog.dart';
import 'package:anx_reader/widgets/statistic/statistics_dashboard_title.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'ai_delivery_test.dart' show alice, bob, answer;
import 'ai_permissions.dart';

class _Total extends TotalReadingTime {
  @override
  Future<int> build() async => 123456789;
}

class _Chart extends StatisticData {
  @override
  Future<StatisticDataModel> build() async => StatisticDataModel.mock();
}

StatisticsPeriod _period(
  ChartMode mode, {
  bool day = false,
  DateTime? now,
  DateTime? date,
}) => StatisticsPeriod.fromChart(
  StatisticDataModel.mock().copyWith(
    date: date ?? DateTime(2024, 2, 29),
    mode: mode,
    isSelectingDay: day,
  ),
  now: now ?? DateTime(2025, 1, 2),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Database db;
  late ReadingStatistics week;
  setUpAll(() async {
    sqfliteFfiInit();
    db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    await db.execute(createBookSQL);
    await db.execute(createReadingTimeSQL);
    await db.execute(createNoteSQL);
    await db.execute('ALTER TABLE tb_notes ADD COLUMN reader_note TEXT');
    for (var i = 1; i <= 3; i++) {
      await db.insert('tb_books', {
        'id': i,
        'title': 'Private Book $i',
        'create_time': DateTime(2024, 1, i).toIso8601String(),
        'reading_percentage': 0.5,
        'file_path': 'PRIVATE-FILE',
        'author': 'PRIVATE-AUTHOR',
        'description': 'PRIVATE-CONTENT',
        'is_deleted': i == 3 ? 1 : 0,
      });
    }
    for (final (id, date, seconds) in [
      (1, '2024-02-25', 2000),
      (1, '2024-02-26', 180),
      (1, '2024-02-27', 120),
      (2, '2024-02-27', 40),
      (3, '2024-02-29', 30),
      (2, '2024-03-01', 50),
      (1, '2024-03-04', 500),
      (2, '2024-03-05', 0),
    ]) {
      await db.insert('tb_reading_time', {
        'book_id': id,
        'date': date,
        'reading_time': seconds,
      });
    }
    for (final date in ['2024-02-26', '2024-02-29', '2024-03-04']) {
      await db.insert('tb_notes', {
        'book_id': 1,
        'content': 'PRIVATE-QUOTE',
        'reader_note': 'PRIVATE-NOTE',
        'create_time': '${date}T21:41:00.000',
      });
    }
    week = await ReadingStatistics.load(db, _period(ChartMode.week));
  });
  tearDownAll(() => db.close());
  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'aiRpm': 0,
      'aiPrivacy': privacyFixture({AiExtra.activity, AiExtra.counts}),
    });
    await Prefs().initPrefs();
    Prefs().saveAiProviders([alice, bob]);
    Prefs().selectedAiService = alice.id;
  });

  test('selected day, weekly boundary, leap month, current period and heatmap aggregates', () async {
    expect(week.range, '2024-02-26 至 2024-03-03');
    expect(
      (week.days, week.seconds, week.streak, week.notes, week.bookCount),
      (4, 420, 2, 2, 3),
    );
    final daily = await ReadingStatistics.load(
      db,
      _period(ChartMode.heatmap, day: true),
    );
    expect(
      (daily.range, daily.seconds, daily.days, daily.notes),
      ('2024-02-29', 30, 1, 1),
    );
    expect(daily.listedBooks, 0);
    final month = await ReadingStatistics.load(db, _period(ChartMode.month));
    expect(month.range, '2024-02-01 至 2024-02-29');
    expect(month.seconds, 2370);
    final partial = await ReadingStatistics.load(
      db,
      _period(ChartMode.week, now: DateTime(2024, 2, 27)),
    );
    expect(partial.range, '2024-02-26 至 2024-02-27');
    expect(partial.seconds, 340);
    final year = await ReadingStatistics.load(db, _period(ChartMode.year));
    expect(year.interval, '月');
    expect(year.seconds, 2920);
    final all = await ReadingStatistics.load(db, _period(ChartMode.heatmap));
    expect(all.range, '2024-02-25 至 2025-01-02');
    expect(all.days, 6);
    expect(all.seconds, 2920);
    final empty = await ReadingStatistics.load(
      db,
      _period(ChartMode.week, day: true, date: DateTime(2024, 3, 5)),
    );
    expect(empty.seconds, 0);
    expect(
      () => ReadingAnalysisRequest(
        recipient: alice,
        statistics: empty,
        prompt: 'test',
        includeBooks: false,
      ),
      throwsStateError,
    );
  });

  test('scoped approval, exact data allowlist, optional book names, no note or old chat content', () async {
    ReadingAnalysisRequest plan({
      bool books = false,
      ReadingStatistics? data,
    }) => ReadingAnalysisRequest(
      recipient: alice,
      statistics: data ?? week,
      prompt: '每周复盘',
      includeBooks: books,
    );
    final plain = plan();
    final detailed = plan(books: true);
    expect(plain.scope, isNot(detailed.scope));
    expect(
      plain.scope,
      isNot(
        plan(data: await ReadingStatistics.load(db, _period(ChartMode.heatmap)))
            .scope,
      ),
    );
    for (final alternate in [
      bob,
      alice.copyWith(model: 'new-model'),
      alice.copyWith(url: 'https://other.invalid/v1'),
    ]) {
      expect(
        plain.scope,
        isNot(
          ReadingAnalysisRequest(
            recipient: alternate,
            statistics: week,
            prompt: 'x',
            includeBooks: false,
          ).scope,
        ),
      );
    }
    expect(plain.content, isNot(contains('Private Book')));
    expect(detailed.content, contains('Private Book 1'));
    expect(detailed.content, contains('Private Book 2'));
    expect(detailed.content, isNot(contains('Private Book 3')));
    expect(detailed.content, contains('"当前进度百分比": 50'));
    expect(detailed.content, contains('"本期阅读秒数": 300'));
    expect(detailed.content, isNot(contains('PRIVATE-')));
    expect(detailed.content, isNot(contains('2024-03-04')));
    await Prefs().setReadingAnalysisApprovedScope(plain.scope);
    final backup = await Prefs().buildPrefsBackupMap();
    expect(backup.toString(), isNot(contains(plain.scope)));
    await Prefs().initPrefs();
    expect(Prefs().readingAnalysisApprovedScope, plain.scope);
  });

  test(
    'book lists limit dates, totals, notes and ranking before the preview',
    () async {
      final prefs = Prefs();
      final first = privacyBookKey(1, DateTime(2024, 1, 1));
      final second = privacyBookKey(2, DateTime(2024, 1, 2));
      ReadingAnalysisRequest preview(ReadingStatistics data) =>
          ReadingAnalysisRequest(
            recipient: alice,
            statistics: data,
            prompt: '复盘',
            includeBooks: true,
          );
      final stale = preview(week);
      await prefs.saveAiBookRule(
        AiData.readingInfo,
        AiBookRule(
          onlyListed: true,
          whitelist: {second},
          uses: {AiExtra.activity},
        ),
      );
      expect(() => preview(week), throwsA(isA<AiPrivacyDenied>()));
      await expectLater(
        ReadingAnalysisRun(stale, active: () => true).answers().drain<void>(),
        throwsA(isA<AiPrivacyDenied>()),
      );
      final filtered = await ReadingStatistics.load(
        db,
        _period(ChartMode.week),
      );
      expect(filtered.seconds, 90);
      expect(filtered.days, 2);
      expect(filtered.bookCount, 1);
      expect(filtered.notes, 0);
      final current = preview(filtered);
      expect(current.content, contains('Private Book 2'));
      expect(current.content, isNot(contains('Private Book 1')));
      expect(current.content, isNot(contains('2024-02-29')));
      expect(
        ReadingAnalysisRun(current, active: () => true).job.current,
        isTrue,
      );
      await prefs.saveAiBookRule(
        AiData.readingInfo,
        AiBookRule(blacklist: {second}, uses: {AiExtra.activity}),
      );
      await prefs.saveAiBookRule(
        AiData.notes,
        AiBookRule(blacklist: {first}, uses: {AiExtra.counts}),
      );
      final other = await ReadingStatistics.load(db, _period(ChartMode.week));
      expect(other.seconds, 330);
      expect(other.notes, 0);
      expect(preview(other).content, isNot(contains('Private Book 2')));
      await prefs.saveAiBookRule(AiData.notes, const AiBookRule.basic());
      final noCounts = await ReadingStatistics.load(
        db,
        _period(ChartMode.week),
      );
      expect(preview(noCounts).content, isNot(contains('笔记')));
    },
  );

  test(
    'statistics omit note counts and stale previews cannot be sent',
    () async {
      ReadingAnalysisRequest preview() => ReadingAnalysisRequest(
        recipient: alice,
        statistics: week,
        prompt: '复盘',
        includeBooks: true,
      );
      final original = preview();
      expect(original.content, contains('新增笔记和标注条数'));
      await Prefs().saveAiPrivacy({AiData.readingInfo});
      final limited = preview();
      expect(limited.scope, isNot(original.scope));
      expect(limited.content, isNot(contains('笔记')));
      expect(limited.disclosure, isNot(contains('笔记')));
      expect(limited.content, contains('Private Book'));
      Future<void> denied(ReadingAnalysisRequest plan) => expectLater(
        ReadingAnalysisRun(plan, active: () => true).answers().drain<void>(),
        throwsA(isA<AiPrivacyDenied>()),
      );
      await denied(original);
      await Prefs().saveAiPrivacy({AiData.notes});
      await denied(limited);
    },
  );

  testWidgets(
    'the statistics header keeps the analysis action visible on a narrow screen',
    (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            statisticDataProvider.overrideWith(_Chart.new),
            totalReadingTimeProvider.overrideWith(_Total.new),
          ],
          child: MaterialApp(
            locale: const Locale('zh'),
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: const Scaffold(
              body: SizedBox(width: 306, child: StatisticsDashboardTitle()),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final button = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, 'AI 分析'),
      );
      expect(button.onPressed, isNotNull);
      expect(tester.takeException(), isNull);
    },
  );

  Future<void> open(WidgetTester tester) async {
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          locale: const Locale('zh'),
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: Scaffold(
            body: ReadingAnalysisDialog(statistics: Future.value(week)),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, String label) async {
    final target = find.text(label).last;
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    await tester.tap(target);
    if (label == '发送并分析') {
      // Give the SDK's SSE stream cancellation a real event-loop turn
      // before waiting for the progress animation to settle in FakeAsync.
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      }
    }
    await tester.pumpAndSettle();
  }

  testWidgets(
    'missing model cannot submit and prompt reset restores the local default',
    (tester) async {
      Prefs().selectedAiService = 'missing';
      Prefs().saveAiPrompt(AiPrompts.readingAnalysis, 'custom');
      await open(tester);
      expect(find.text('请先配置默认 AI 模型'), findsOneWidget);
      expect(find.text('custom'), findsOneWidget);
      final start = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, '开始分析'),
      );
      expect(start.onPressed, isNull);
      await tap(tester, '恢复默认');
      expect(Prefs().getAiPrompt(AiPrompts.readingAnalysis), 'custom');
      await tap(tester, '保存提示词');
      expect(
        Prefs().getAiPrompt(AiPrompts.readingAnalysis),
        AiPrompts.readingAnalysis.getPrompt(),
      );
    },
  );

  testWidgets(
    'preview matches actual SDK POST, cancel sends nothing, scoped reminder can be restored',
    (tester) async {
      tester.view.physicalSize = const Size(420, 820);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final sent = <http.Request>[];
      await http.runWithClient(
        () async {
          await open(tester);
          expect(sent, isEmpty);
          await tester.enterText(find.byType(TextField), '请给出三条具体建议');
          await tester.pumpAndSettle();
          await tap(tester, '保存提示词');
          expect(Prefs().getAiPrompt(AiPrompts.readingAnalysis), '请给出三条具体建议');
          await tap(tester, '开始分析');
          expect(find.text('发送阅读数据给 AI？'), findsOneWidget);
          expect(find.textContaining('https://alpha.invalid'), findsWidgets);
          await tap(tester, '相同模型和数据范围不再提醒');
          await tap(tester, '取消');
          expect(Prefs().readingAnalysisApprovedScope, isNull);
          expect(sent, isEmpty);
          await tap(tester, '开始分析');
          await tap(tester, '查看完整发送内容');
          final preview = tester
              .widget<SelectableText>(find.byType(SelectableText))
              .data!;
          expect(preview, contains('请给出三条具体建议'));
          expect(preview, isNot(contains('Private Book')));
          await tap(tester, '相同模型和数据范围不再提醒');
          await tap(tester, '发送并分析');
          expect(sent.single.url.host, 'alpha.invalid');
          final body = jsonDecode(sent.single.body) as Map;
          expect(body['model'], alice.model);
          expect(body['tools'], isNull);
          final messages = body['messages'] as List;
          expect(messages, hasLength(2));
          expect(messages.map((m) => m['content']).join('\n\n'), preview);
          expect(sent.single.body, isNot(contains('PRIVATE-')));
          expect(
            tester.widget<StyledMarkdown>(find.byType(StyledMarkdown)).data,
            '每天读十分钟',
          );
          await tap(tester, '调整分析');
          await tap(tester, '发送并分析');
          expect(sent, hasLength(2));
          await tap(tester, '调整分析');
          await tap(tester, '附上书名和当前进度');
          await tap(tester, '开始分析');
          expect(find.textContaining('2 本书的书名'), findsOneWidget);
          await tap(tester, '发送并分析');
          expect(sent, hasLength(3));
          expect(sent.last.body, contains('Private Book 1'));
          expect(sent.last.body, isNot(contains('PRIVATE-')));
          await tap(tester, '调整分析');
          await tap(tester, '附上书名和当前进度');
          await tap(tester, '恢复发送提醒');
          expect(Prefs().readingAnalysisApprovedScope, isNull);
          await tap(tester, '开始分析');
          expect(find.text('发送阅读数据给 AI？'), findsOneWidget);
          await tap(tester, '取消');
          await tester.pumpWidget(const SizedBox());
        },
        () => MockClient((req) async {
          sent.add(req);
          return answer('每天读十分钟');
        }),
      );
    },
  );

  testWidgets(
    'recipient changes during confirmation abort, stop discards late results',
    (tester) async {
      final delayed = Completer<http.Response>();
      final sent = <http.Request>[];
      await http.runWithClient(
        () async {
          await open(tester);
          final container = ProviderScope.containerOf(
            tester.element(find.byType(ReadingAnalysisDialog)),
            listen: false,
          );
          await tap(tester, '开始分析');
          container
              .read(aiProvidersProvider.notifier)
              .setSelectedProvider(bob.id);
          await tap(tester, '发送并分析');
          expect(sent, isEmpty);
          expect(find.textContaining('接收模型已变更'), findsOneWidget);
          await tap(tester, '开始分析');
          await tester.tap(find.text('发送并分析'));
          await tester.pump(const Duration(milliseconds: 500));
          await tester.pump(const Duration(milliseconds: 500));
          expect(sent.single.url.host, 'beta.invalid');
          await tester.tap(find.text('停止分析'));
          await tester.pumpAndSettle();
          delayed.complete(answer('LATE'));
          await tester.pumpAndSettle();
          expect(find.byType(StyledMarkdown), findsNothing);
          expect(find.text('已停止分析'), findsOneWidget);
          expect(sent, hasLength(1));
          await tester.pumpWidget(const SizedBox());
        },
        () => MockClient((req) {
          sent.add(req);
          return delayed.future;
        }),
      );
    },
  );
}
