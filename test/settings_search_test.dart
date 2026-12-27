import 'package:anx_reader/widgets/common/reader_slider.dart';

import 'dart:async';
import 'dart:convert';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/dao/search_repository.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/models/book.dart';
import 'package:anx_reader/models/search_note_group.dart';
import 'package:anx_reader/models/search_result_data.dart';
import 'package:anx_reader/page/search/search_page.dart';
import 'package:anx_reader/page/search/settings_index.dart';
import 'package:anx_reader/page/settings_page/ai_provider_list_page.dart';
import 'package:anx_reader/page/settings_page/reading_layout.dart';
import 'package:anx_reader/page/settings_page/settings_area.dart';
import 'package:anx_reader/providers/ai_providers.dart';
import 'package:anx_reader/providers/search.dart';
import 'package:anx_reader/service/ai/settings_finder.dart';
import 'package:anx_reader/utils/platform_utils.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'ai_delivery_test.dart' show alice, bob, answer;

class _Library extends SearchRepository {
  final queries = <String>[];
  bool offline = false;
  @override
  Future<SearchResultData> search(
    String keyword, {
    int? bookId,
    DateTime? from,
    DateTime? to,
    int? limit,
  }) async {
    queries.add(keyword);
    if (offline) throw StateError('private database detail');
    return SearchResultData(
      books: const [],
      noteGroups: [
        SearchNoteGroup(
          book: Book.mock().copyWith(title: 'PRIVATE-NOTE'),
          notes: const [],
        ),
      ],
    );
  }
}

void main() {
  late _Library library;
  final ai = find.byKey(const ValueKey('ai-find-settings'));
  final input = find.byType(TextField);
  final settings = find.byKey(const ValueKey('search-settings'));
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await Prefs().initPrefs();
    Prefs().saveAiProviders([alice, bob]);
    Prefs().selectedAiService = alice.id;
    library = _Library();
  });

  Future<void> open(
    WidgetTester tester, {
    bool settingsOnly = false,
    Locale locale = const Locale('zh', 'CN'),
  }) async {
    await tester.runAsync(() => L10n.delegate.load(locale));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [searchRepositoryProvider.overrideWithValue(library)],
        child: MaterialApp(
          locale: locale,
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: SearchPage(settingsOnly: settingsOnly),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> type(WidgetTester tester, String text) async {
    await tester.enterText(input, text);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
  }

  Future<void> settleModel(WidgetTester tester) async {
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    }
    await tester.pumpAndSettle(
      const Duration(milliseconds: 50),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 4),
    );
  }

  testWidgets(
    'localized catalog covers every enabled settings area and ranks aliases',
    (tester) async {
      await open(tester);
      final context = tester.element(find.byType(SearchPage));
      final l = L10n.of(context);
      final links = settingsIndex(context);
      expect(
        links.where((s) => s.isArea).map((s) => s.area),
        containsAll(SettingsArea.available),
      );
      expect(links.length, greaterThan(95));
      expect(links.any((s) => s.title == 'Developer Options'), isFalse);
      for (final entry in links) {
        expect(
          SettingLink.search(links, entry.title, l),
          contains(entry),
          reason: entry.path(l),
        );
      }
      for (final item in {
        '夜间模式': l.settingsAppearanceTheme,
        '圆角': l.componentRadius,
        '图标线宽': l.componentIconStrokeWidth,
        'Liquid Glass': l.componentHighMaterial,
        '动效': l.componentMotion,
        '字体大小': l.readingPageFontSize,
        '横向滚动': l.pageTurningStyle,
        '选中高亮': l.readingPageAutoMarkSelection,
        '怎么打开自动同步': '自动同步',
        'WebDAV': '加密同步 · 云存储服务',
        's3': '加密同步 · 云存储服务',
        '换声音': l.settingsNarrateTtsVoiceModels,
        '边说边转文字': '语音识别',
        '清理缓存': l.storageClearCache,
        'api key': l.settingsAiProviders,
        'DeepL': l.translationServiceConfiguration,
        if (AnxPlatform.isDesktop) '语音快捷键': '呼出语音助手',
      }.entries) {
        final result = SettingLink.search(links, item.key, l);
        expect(
          result.map((s) => s.title),
          contains(item.value),
          reason: item.key,
        );
      }
      expect(library.queries, isEmpty);
    },
  );

  testWidgets(
    'books and notes remain local, setting results jump and preserve the query',
    (tester) async {
      await open(tester);
      await type(tester, '夜间模式');
      expect(library.queries, ['夜间模式']);
      expect(find.text('PRIVATE-NOTE'), findsOneWidget);
      expect(find.text('主题'), findsOneWidget);
      await tester.tap(find.text('主题'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('setting-match-主题')), findsOneWidget);
      expect(Prefs().themeMode, ThemeMode.system);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('夜间模式'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('search-notes')));
      await tester.pumpAndSettle();
      expect(find.text('主题'), findsNothing);
      expect(find.text('PRIVATE-NOTE'), findsOneWidget);
      expect(ai, findsNothing);
      await tester.tap(settings);
      await tester.pumpAndSettle();
      await type(tester, '选中高亮');
      expect(find.text('PRIVATE-NOTE'), findsNothing);
      await tester.tap(find.text('选中即标注'));
      await tester.pumpAndSettle();
      final target = find.byKey(const ValueKey('setting-match-选中即标注'));
      expect(target, findsOneWidget);
      expect(tester.getCenter(target).dy, inInclusiveRange(0, 600));
      expect(library.queries, isNot(contains('选中高亮')));
    },
  );

  testWidgets(
    'compact search, clear cancels debounce, database errors never block settings',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 560));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await open(tester);
      await tester.enterText(input, 'WebDAV');
      await tester.pump();
      await tester.tap(find.byIcon(Icons.close_rounded));
      await tester.pump(const Duration(milliseconds: 400));
      expect(library.queries, isEmpty);
      library.offline = true;
      await type(tester, 'WebDAV');
      expect(find.text('加密同步 · 云存储服务'), findsOneWidget);
      expect(find.textContaining('private database'), findsNothing);
      expect(ai, findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('reading controls work from search with no book open', (
    tester,
  ) async {
    await open(tester, settingsOnly: true);
    final l = L10n.of(tester.element(input));
    await type(tester, '字体大小');
    await tester.tap(find.widgetWithText(ListTile, l.readingPageFontSize));
    await tester.pumpAndSettle();
    expect(find.byType(ReadingLayoutPage), findsOneWidget);
    final target = find.byKey(
      ValueKey('setting-match-${l.readingPageFontSize}'),
    );
    final slider = find.descendant(
      of: target,
      matching: find.byType(ReaderSlider),
    );
    expect(slider, findsOneWidget);
    final before = Prefs().bookStyle.fontSize;
    await tester.drag(slider, const Offset(132, 0));
    await tester.pumpAndSettle();
    expect(Prefs().bookStyle.fontSize, isNot(before));
    expect(tester.takeException(), isNull);
  });

  testWidgets('search opens the typography selector without an open book', (
    tester,
  ) async {
    await open(tester, settingsOnly: true);
    final l = L10n.of(tester.element(input));
    await type(tester, l.typographyChinese);
    await tester.tap(find.widgetWithText(ListTile, l.readingTypography));
    await tester.pumpAndSettle();
    final selector = find.byKey(
      ValueKey('setting-match-${l.readingTypography}'),
    );
    expect(selector, findsOneWidget);
    await tester.tap(
      find.descendant(of: selector, matching: find.text(l.typographyOriginal)),
    );
    await tester.pumpAndSettle();
    expect(Prefs().useBookStyles, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'English app still matches translated labels without reading library data',
    (tester) async {
      await open(tester, settingsOnly: true, locale: const Locale('en'));
      final l = L10n.of(tester.element(input));
      await type(tester, 'font size');
      expect(
        find.widgetWithText(ListTile, l.readingPageFontSize),
        findsOneWidget,
      );
      await type(tester, 'Dark mode');
      expect(find.text(l.settingsAppearanceTheme), findsOneWidget);
      expect(library.queries, isEmpty);
    },
  );

  testWidgets(
    'AI receives only the submitted query and controlled names, returns real links',
    (tester) async {
      final requests = <http.Request>[];
      // Linux and Windows read the plugin store instead of the native channel.
      FlutterSecureStorage.setMockInitialValues({});
      const channel = MethodChannel('anx/voice-device');
      final messenger = tester.binding.defaultBinaryMessenger;
      final vaultCalls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        vaultCalls.add(call.method);
        return false;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      const question = '桌面上飘着的小话筒怎么藏起来';
      await http.runWithClient(
        () async {
          await open(tester);
          await type(tester, question);
          expect(find.textContaining('alpha.invalid'), findsOneWidget);
          expect(requests, isEmpty);
          await tester.testTextInput.receiveAction(TextInputAction.search);
          await tester.pumpAndSettle();
          expect(requests, isEmpty);
          await tester.tap(ai);
          await settleModel(tester);
          expect(requests, hasLength(1));
          expect(requests.single.url.toString(), alice.url);
          final body = utf8.decode(requests.single.bodyBytes);
          expect(body, isNot(contains('PRIVATE-NOTE')));
          expect(body, isNot(contains('a-key')));
          expect(body, isNot(contains('b-key')));
          expect(body, isNot(contains('beta.invalid')));
          final decoded = jsonDecode(body);
          expect(decoded['tools'], isNull);
          expect(decoded['model'], alice.model);
          expect(decoded['messages'], hasLength(2));
          final payload =
              jsonDecode(decoded['messages'].last['content'] as String) as Map;
          expect(payload.keys, unorderedEquals(['query', 'settings']));
          expect(payload['query'], question);
          expect(find.text('AI 推荐'), findsOneWidget);
          expect(find.text('显示悬浮麦克风'), findsOneWidget);
          expect(find.textContaining('malicious.invalid'), findsNothing);
          final wasVisible = Prefs().showVoiceAssistant;
          expect(vaultCalls, isEmpty);
          await tester.tap(find.text('显示悬浮麦克风'));
          await tester.pumpAndSettle();
          expect(
            find.byKey(const ValueKey('setting-match-显示悬浮麦克风')),
            findsOneWidget,
          );
          expect(Prefs().showVoiceAssistant, wasVisible);
          expect(vaultCalls, everyElement('contains'));
          expect(await const FlutterSecureStorage().readAll(), isEmpty);
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
          await type(tester, '夜间模式');
          expect(find.text('AI 推荐'), findsNothing);
          expect(requests, hasLength(1));
        },
        () => MockClient((req) async {
          requests.add(req);
          final messages =
              jsonDecode(utf8.decode(req.bodyBytes))['messages'] as List;
          final payload = jsonDecode(messages.last['content'] as String);
          final names = payload['settings'] as Map;
          final key = names.keys.firstWhere(
            (i) => names[i].endsWith('显示悬浮麦克风'),
          ) as String;
          return answer(
            '{"ids":[$key,99999,$key,"https://malicious.invalid"]}',
          );
        }),
      );
    },
  );

  testWidgets(
    'invalid responses leave local settings usable and excessive input stays local',
    (tester) async {
      var calls = 0;
      await http.runWithClient(
        () async {
          await open(tester, settingsOnly: true);
          final l = L10n.of(tester.element(input));
          await type(tester, '字' * (SettingsFinder.maxQuery + 1));
          await tester.tap(ai);
          await tester.pumpAndSettle();
          expect(find.text(l.settingsSearchLimit), findsOneWidget);
          expect(calls, 0);
          await type(tester, '夜间模式');
          await tester.tap(ai);
          await settleModel(tester);
          expect(find.text(l.settingsSearchFailure), findsOneWidget);
          expect(find.text(l.settingsAppearanceTheme), findsOneWidget);
          expect(find.textContaining('malicious.invalid'), findsNothing);
          expect(calls, 1);
        },
        () => MockClient((_) async {
          calls++;
          return answer('https://malicious.invalid/never-open');
        }),
      );
    },
  );

  testWidgets(
    'pending AI result is invalidated by editing, cancellation or provider switch',
    (tester) async {
      final pending = <Completer<http.Response>>[];
      await http.runWithClient(
        () async {
          await open(tester, settingsOnly: true);
          for (final action in ['edit', 'stop', 'switch']) {
            await type(tester, '随便描述$action');
            await tester.tap(ai);
            await tester.pump(const Duration(milliseconds: 40));
            expect(pending, isNotEmpty);
            switch (action) {
              case 'edit':
                await tester.enterText(input, '自动同步');
              case 'stop':
                await tester.tap(ai);
              case 'switch':
                final container = ProviderScope.containerOf(
                  tester.element(input),
                  listen: false,
                );
                container
                    .read(aiProvidersProvider.notifier)
                    .setSelectedProvider(bob.id);
            }
            await tester.pump();
            pending.last.complete(answer('{"ids":[0]}'));
            await settleModel(tester);
            expect(find.text('AI 推荐'), findsNothing);
          }
          expect(pending, hasLength(3));
          expect(library.queries, isEmpty);
        },
        () => MockClient((req) {
          final reply = Completer<http.Response>();
          pending.add(reply);
          return reply.future;
        }),
      );
    },
  );

  testWidgets(
    'without a usable model the button opens configuration and never sends',
    (tester) async {
      Prefs().selectedAiService = 'missing';
      var calls = 0;
      await http.runWithClient(
        () async {
          await open(tester, settingsOnly: true);
          await tester.tap(ai);
          await tester.pumpAndSettle();
          expect(find.byType(AiProviderListPage), findsNothing);
          await type(tester, '怎么自定义模型');
          await tester.tap(ai);
          await tester.pumpAndSettle();
          expect(find.byType(AiProviderListPage), findsOneWidget);
          expect(calls, 0);
          expect(library.queries, isEmpty);
        },
        () => MockClient((_) async {
          calls++;
          return answer('[]');
        }),
      );
    },
  );

  test('ignore unknown, duplicate or excess IDs and never interpret free text as a link', () {
    expect(
      SettingsFinder.parse('```json\n{"ids":[2,2,9,-1,"0",0,1,3,4,5]}\n```', 6),
      [2, 0, 1, 3, 4],
    );
    expect(SettingsFinder.parse('{"ids":[]}', 4), isEmpty);
    for (final value in [
      'not json',
      '{"url":"https://malicious.invalid"}',
      '{"ids":["url",200]}',
    ]) {
      expect(() => SettingsFinder.parse(value, 4), throwsFormatException);
    }
  });
}
