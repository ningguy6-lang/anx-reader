import 'package:anx_reader/service/ai/privacy.dart';
import 'dart:async';
import 'dart:convert';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/enums/ai_prompts.dart';
import 'package:anx_reader/enums/lang_list.dart';
import 'package:anx_reader/enums/translation_mode.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/models/ai_provider.dart';
import 'package:anx_reader/service/translate/index.dart';
import 'package:anx_reader/service/translate/reading_translation.dart';
import 'package:anx_reader/service/translate/selection_translation.dart';
import 'package:anx_reader/utils/webView/epub_webview_controller.dart';
import 'package:anx_reader/widgets/reading_page/reading_translation_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'ai_permissions.dart';

const model = AiProvider(
  id: 'fake',
  title: 'Demo',
  model: 'testing',
  url: 'https://example.invalid/v1',
  protocol: AiProtocol.openai,
  apiKeys: [AiApiKey(id: 'a', key: 'test-only')],
);

ReadingTranslationOptions options(ReadingQuality quality) =>
    ReadingTranslationOptions(
      service: TranslateService.ai,
      to: LangListEnum.simplifiedChinese,
      quality: quality,
    );

class _Web extends Fake implements EpubWebViewController {
  final handlers = <String, EpubJavaScriptHandler>{};
  final sent = <String>[];
  @override
  void addJavaScriptHandler({
    required String handlerName,
    required EpubJavaScriptHandler callback,
  }) {
    handlers[handlerName] = callback;
  }

  @override
  Future<void> execute(String source) async {
    sent.add(source);
  }

  Future<dynamic> batch({int id = 1}) async =>
      handlers['translateReadingBatch']!([
        {
          'id': id,
          'parts': ['bank'],
          'context': 'near a river',
        },
      ]);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late List<String> prompts;
  late SelectionModel generate;

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'locale': 'zh-CN',
      'aiRpm': 0,
      'aiPrivacy': privacyFixture({AiExtra.context}),
    });
    await Prefs().initPrefs();
    Prefs().saveAiProviders([model]);
    Prefs().selectedAiService = model.id;
    prompts = [];
    generate = (_, messages) {
      prompts.add(messages.last.contentAsString);
      return Stream.value('{"0":"河岸"}');
    };
  });

  test('one call per standard batch, full text instructions and stable numeric IDs', () async {
    Prefs().saveAiPrompt(AiPrompts.fullTextTranslate, '自然流畅，保留专有名词');
    final session = ReadingTranslationSession(
      options(ReadingQuality.standard),
      model: TranslationModelSession(model, (_, messages) {
        prompts.add(messages.last.contentAsString);
        return Stream.value('```json\n{"1":"流水","0":"河岸"}\n```');
      }),
      lookup: (_, _) async => fail('no lookup in standard mode'),
    );
    final answer = await session.translate([
      'bank',
      'river',
    ], 'sensitive context');
    expect(answer, ['河岸', '流水']);
    expect(prompts.single, contains('自然流畅'));
    expect(prompts.single, contains('简体中文'));
    expect(prompts.single, contains('"1":"river"'));
    expect(prompts.single, isNot(contains('sensitive context')));
  });

  test(
    'extended mode caps a shared context even with oversized bridge input',
    () async {
      final session = ReadingTranslationSession(
        options(ReadingQuality.extended),
        model: TranslationModelSession(model, generate),
      );
      await session.translate(['bank'], '${'字' * 15000} tail');
      expect('字'.allMatches(prompts.single), hasLength(12000));
      expect(prompts.single, isNot(contains('tail')));
    },
  );

  test(
    'ahead and prior context require separate approval from keyword lookup',
    () async {
      final standard = options(ReadingQuality.research);
      expect(standard.bridge(0)['context'], 0);
      final session = ReadingTranslationSession(
        standard,
        model: TranslationModelSession(model, generate),
      );
      await expectLater(
        session.translate(['book'], 'private', page: 1),
        throwsStateError,
      );
      expect(prompts, isEmpty);
      const opted = ReadingTranslationOptions(
        service: TranslateService.ai,
        to: LangListEnum.simplifiedChinese,
        quality: ReadingQuality.research,
        includePrevious: true,
      );
      expect(opted.sameTranslation(standard), isFalse);
      expect(opted.bridge(1)['context'], 12000);
      await ReadingTranslationSession(
        opted,
        model: TranslationModelSession(model, generate),
      ).translate(['book'], 'approved');
      expect(prompts.single, contains('approved'));
    },
  );

  test('research requests one current-book example lookup per batch', () async {
    final session = ReadingTranslationSession(
      options(ReadingQuality.research),
      model: TranslationModelSession(model, (_, messages) {
        prompts.add(messages.last.contentAsString);
        return Stream.value(prompts.length == 1 ? 'bank' : '{"0":"河岸"}');
      }),
      lookup: (term, source) async {
        expect(term, 'bank');
        expect(source, 'on the bank');
        return [
          'example bank 1',
          'example bank 2',
          'example bank 3',
          'example bank 4',
        ];
      },
    );
    await session.translate(['on the bank'], 'longer context');
    expect(prompts, hasLength(2));
    expect(prompts.first, isNot(contains('longer context')));
    expect(prompts.last, isNot(contains('longer context')));
    expect(prompts.last, contains('example bank 3'));
    expect(prompts.last, isNot(contains('example bank 4')));
  });

  test(
    'closing a book cancels a pending lookup and prevents paid follow-up',
    () async {
      final started = Completer<void>();
      final release = Completer<List<String>>();
      final session = ReadingTranslationSession(
        options(ReadingQuality.research),
        model: TranslationModelSession(model, (_, messages) {
          prompts.add(messages.last.contentAsString);
          return Stream.value('bank');
        }),
        lookup: (term, source) {
          started.complete();
          return release.future;
        },
      );
      final work = session.translate(['bank'], '');
      await started.future;
      session.close();
      release.complete(['bank two']);
      await expectLater(work, throwsStateError);
      expect(prompts, hasLength(1));
    },
  );

  test('partial replies, malformed IDs and unbounded inputs are rejected without retries', () async {
    for (final raw in [
      '{"0":"a"}',
      '{"0":"a","3":"b"}',
      '{"0":"a","1":""}',
      'text',
      '[]',
    ]) {
      expect(
        () => ReadingTranslationSession.decodeBatch(raw, 2),
        throwsFormatException,
      );
    }
    final session = ReadingTranslationSession(
      options(ReadingQuality.standard),
      model: TranslationModelSession(model, generate),
    );
    for (final parts in <List<String>>[
      [],
      [''],
      ['a' * 3201],
      List.filled(13, 'a'),
    ]) {
      await expectLater(session.translate(parts, ''), throwsFormatException);
    }
    expect(prompts, isEmpty);
  });

  test('per-book options persist without auto-start or changing selection translation', () async {
    Prefs().translateService = TranslateService.googleApi;
    const settings = ReadingTranslationOptions(
      service: TranslateService.ai,
      to: LangListEnum.japanese,
      display: TranslationModeEnum.translationOnly,
      quality: ReadingQuality.research,
      ahead: 5,
    );
    await settings.save(43);
    final loaded = ReadingTranslationOptions.load(43);
    expect(loaded.ahead, 5);
    expect(loaded.to, LangListEnum.japanese);
    expect(loaded.quality, ReadingQuality.research);
    expect(loaded.display, TranslationModeEnum.translationOnly);
    expect(ReadingTranslationOptions.load(44).ahead, 0);
    expect(Prefs().translateService, TranslateService.googleApi);
    expect(Prefs().getBookTranslationMode(43), TranslationModeEnum.off);
    expect(jsonEncode(loaded.bridge(1)), isNot(contains('test-only')));
  });

  Finder key(String name) => find.byKey(ValueKey(name));
  Future<void> press(WidgetTester tester, Finder target) async {
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  Future<ReadingTranslationController> mount(
    WidgetTester tester,
    _Web web,
  ) async {
    final controller = ReadingTranslationController(43, (_, _) async => []);
    controller.bind(web);
    controller.loaded();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [selectionModelProvider.overrideWithValue(generate)],
        child: MaterialApp(
          locale: const Locale('zh'),
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) => Stack(
                children: [
                  Center(
                    child: TextButton(
                      onPressed: () => controller.configure(context, ref),
                      child: const Text('open'),
                    ),
                  ),
                  ReadingTranslationShortcut(
                    controller: controller,
                    onPressed: () => controller.configure(context, ref),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return controller;
  }

  testWidgets(
    'no request before confirmation, cancel is free, manual stop blocks stale events',
    (tester) async {
      final web = _Web();
      final controller = await mount(tester, web);
      expect(await web.batch(), isNull);
      await press(tester, key('read-along-open'));
      await press(tester, key('read-quality-extended'));
      await press(tester, key('read-ahead-3'));
      await press(tester, key('read-along-start'));
      expect(key('read-along-warning'), findsOneWidget);
      expect(find.textContaining('大量 token'), findsWidgets);
      expect(find.textContaining('12,000'), findsWidgets);
      expect(find.textContaining('也可能计费'), findsOneWidget);
      expect(find.textContaining('Demo'), findsWidgets);
      await press(tester, find.text('取消').last);
      expect(controller.active, isFalse);
      expect(web.sent, isEmpty);
      expect(prompts, isEmpty);
      await press(tester, key('read-along-start'));
      await press(tester, key('read-along-confirm'));
      expect(controller.active, isTrue);
      expect(web.sent.single, contains('"ahead":3'));
      expect(await web.batch(id: 99), isNull);
      expect(await web.batch(), ['河岸']);
      expect(prompts.single, contains('near a river'));
      await press(tester, find.text('open'));
      await press(tester, key('read-along-stop'));
      expect(controller.active, isFalse);
      expect(await web.batch(), isNull);
      expect(prompts, hasLength(1));
      expect(web.sent.last, contains('setReadingTranslation(null)'));
    },
  );

  testWidgets(
    'research disclosure on narrow screens and paused mode after a bad response',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(350, 590));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      generate = (_, messages) {
        prompts.add(messages.last.contentAsString);
        return Stream.value(prompts.length == 1 ? 'bank' : 'invalid');
      };
      final web = _Web();
      await mount(tester, web);
      await press(tester, key('read-along-open'));
      await press(tester, key('read-quality-research'));
      await press(tester, key('read-along-start'));
      expect(find.textContaining('多调用一次 AI'), findsWidgets);
      await press(tester, key('read-along-confirm'));
      expect(await web.batch(), isNull);
      await tester.pumpAndSettle();
      expect(find.text('翻译已暂停'), findsOneWidget);
      expect(await web.batch(), isNull);
      expect(prompts, hasLength(2));
      expect(tester.takeException(), isNull);
    },
  );
}
