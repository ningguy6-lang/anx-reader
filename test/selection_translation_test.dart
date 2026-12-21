import 'package:anx_reader/service/ai/privacy.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/enums/ai_prompts.dart';
import 'package:anx_reader/enums/hint_key.dart';
import 'package:anx_reader/enums/lang_list.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/models/ai_provider.dart';
import 'package:anx_reader/service/ai/prompt_generate.dart';
import 'package:anx_reader/service/translate/index.dart';
import 'package:anx_reader/service/translate/selection_translation.dart';
import 'package:anx_reader/widgets/context_menu/excerpt_menu.dart';
import 'package:anx_reader/widgets/context_menu/translation_menu.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'ai_permissions.dart';

const provider = AiProvider(
  id: 'test',
  title: 'Demo',
  url: 'https://example.invalid/v1',
  model: 'demo-model',
  protocol: AiProtocol.openai,
  apiKeys: [AiApiKey(id: 'test', key: 'fake')],
);

Finder key(String id) => find.byKey(ValueKey(id));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late List<String> requests;
  late SelectionModel generate;

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'locale': 'zh-CN',
      'aiRpm': 0,
      'aiPrivacy': privacyFixture({AiExtra.context}),
    });
    await Prefs().initPrefs();
    Prefs().selectedAiService = provider.id;
    Prefs().saveAiProviders([provider]);
    Prefs().setShowHint(HintKey.aiDataSharingConsent, false);
    requests = [];
    generate = (model, messages) {
      expect(model.id, provider.id);
      requests.add(messages.last.contentAsString);
      return Stream.value('译文 ${requests.length}');
    };
  });

  test(
    'defaults to manual AI selection only and preserves explicit choices',
    () {
      expect(Prefs().translateService, TranslateService.ai);
      expect(Prefs().autoTranslateSelection, isFalse);
      expect(Prefs().translateWithContext, isFalse);
      expect(Prefs().fullTextTranslateService, TranslateService.microsoftApi);
      Prefs().translateService = TranslateService.googleApi;
      expect(Prefs().translateService, TranslateService.googleApi);
      Prefs().translateTo = LangListEnum.auto;
      expect(Prefs().translateTo, LangListEnum.simplifiedChinese);
    },
  );

  test(
    'plain instructions and literal braces are retained, data expanded once',
    () {
      const instruction = '直译并保留 {"name": "Ada"}，不额外说明。';
      Prefs().saveAiPrompt(AiPrompts.translate, instruction);
      final rendered = generatePromptTranslate(
        'let x = {{contextText}};',
        '简体中文',
        'English',
        contextText: 'Before {{text}}',
      ).buildString();
      expect(rendered, contains(instruction));
      expect(rendered, contains('let x = {{contextText}};'));
      expect(rendered, contains('简体中文'));
      expect(rendered, contains('Before {{text}}'));
      expect(Prefs().getAiPrompt(AiPrompts.translate), instruction);
      Prefs().saveAiPrompt(
        AiPrompts.translate,
        '{{from_locale}} → {to_locale} / {{text}} / {{contextText}}',
      );
      expect(
        generatePromptTranslate(
          'source',
          'fr',
          'en',
          contextText: 'near',
        ).buildString(),
        'en → fr / source / near',
      );
    },
  );

  test(
    'nearby context is opt-in, bounded and independent of book lookup',
    () async {
      final nearby = 'before ${'字' * 800} NEVER';
      for (final scope in [
        TranslationScope.selection,
        TranslationScope.nearby,
      ]) {
        await SelectionTranslation(provider, generate).translate(
          text: 'passage',
          from: LangListEnum.auto,
          to: LangListEnum.english,
          scope: scope,
          nearby: nearby,
          onText: (_) {},
          lookup: (_) async => fail('Unexpected search'),
        );
      }
      expect(requests.first, isNot(contains('before')));
      expect(requests.last, contains('before'));
      expect(requests.last, isNot(contains('NEVER')));
      expect(requests.last, isNot(contains('字' * 601)));
    },
  );

  test(
    'book mode accepts a literal term and at most three short examples',
    () async {
      final job = SelectionTranslation(provider, (model, messages) {
        requests.add(messages.last.contentAsString);
        return Stream.value(
          requests.length == 1 ? 'bank' : '<think>hidden</think>河岸',
        );
      });
      await job.translate(
        text: 'on the bank',
        from: LangListEnum.auto,
        to: LangListEnum.simplifiedChinese,
        scope: TranslationScope.book,
        nearby: 'private-surroundings',
        lookup: (term) async {
          expect(term, 'bank');
          return [
            'bank',
            'bank 1',
            'bank 1',
            'bank 2',
            'bank 3 ${'a' * 200} END',
            'bank 4',
          ];
        },
        onText: (text) {
          if (text.isNotEmpty) expect(text, '河岸');
        },
      );
      expect(requests, hasLength(2));
      expect(requests.first, isNot(contains('private-surroundings')));
      expect(requests.last, contains('bank 3'));
      expect(requests.last, isNot(contains('END')));
      expect(requests.last, isNot(contains('bank 4')));
      expect(requests.last, isNot(contains('private-surroundings')));
      expect(job.examples, hasLength(3));
      expect(job.examples.last.length, 160);
    },
  );

  test(
    'invalid search terms and unavailable chapters fall back to selection only',
    () async {
      for (final word in ['not-in-the-book', '字' * 41, 'bank']) {
        var calls = 0;
        var searches = 0;
        final job = SelectionTranslation(provider, (_, messages) {
          return Stream.value(++calls == 1 ? word : 'ok');
        });
        await job.translate(
          text: 'on the bank ${'字' * 50}',
          from: LangListEnum.auto,
          to: LangListEnum.english,
          scope: TranslationScope.book,
          onText: (_) {},
          lookup: (_) async {
            searches++;
            throw TimeoutException('book closed');
          },
        );
        expect(searches, word == 'bank' ? 1 : 0);
        expect(calls, 2);
        expect(job.reference, isNull);
      }
    },
  );

  test(
    'closing during a local lookup prevents the next model request',
    () async {
      final release = Completer<List<String>>();
      final searching = Completer<void>();
      final job = SelectionTranslation(provider, (_, messages) {
        requests.add(messages.last.contentAsString);
        return Stream.value('bank');
      });
      final done = job.translate(
        text: 'on the bank',
        from: LangListEnum.auto,
        to: LangListEnum.english,
        scope: TranslationScope.book,
        onText: (_) => fail('closed'),
        lookup: (_) {
          searching.complete();
          return release.future;
        },
      );
      await searching.future;
      job.close();
      release.complete(['bank 2']);
      await done;
      expect(requests, hasLength(1));
    },
  );

  test('actual streaming adapter uses only configured loopback endpoint and no tools', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final received = <Map<String, dynamic>>[];
    server.listen((request) async {
      final body = jsonDecode(await utf8.decoder.bind(request).join());
      received.add(body);
      request.response.headers.contentType = ContentType(
        'text',
        'event-stream',
        charset: 'utf-8',
      );
      for (final fragment in ['河', '岸']) {
        final data = {
          'id': 'fake',
          'object': 'chat.completion.chunk',
          'created': 1,
          'model': 'demo-model',
          'choices': [
            {
              'index': 0,
              'delta': {'role': 'assistant', 'content': fragment},
              'finish_reason': fragment == '岸' ? 'stop' : null,
            },
          ],
        };
        request.response.write('data: ${jsonEncode(data)}\n\n');
      }
      request.response.write('data: [DONE]\n\n');
      await request.response.close();
    });
    final container = ProviderContainer.test();
    final parts = <String>[];
    final job = SelectionTranslation(
      provider.copyWith(url: 'http://127.0.0.1:${server.port}/v1'),
      container.read(selectionModelProvider),
    );
    await HttpOverrides.runWithHttpOverrides(
      () => job.translate(
        text: 'bank',
        from: LangListEnum.english,
        to: LangListEnum.simplifiedChinese,
        scope: TranslationScope.selection,
        onText: parts.add,
        nearby: 'private-nearby',
      ),
      _LoopbackOverrides(),
    );
    expect(parts.last, '河岸');
    expect(received.single['model'], 'demo-model');
    expect(received.single['tools'], isNull);
    expect(received.single['stream'], isTrue);
    expect(jsonEncode(received), isNot(contains('private-nearby')));
  });

  Future<void> pumpPanel(
    WidgetTester tester, {
    String text = 'on the bank',
    Axis axis = Axis.horizontal,
    bool settle = true,
    bool withActions = false,
  }) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [selectionModelProvider.overrideWithValue(generate)],
        child: MaterialApp(
          locale: const Locale('zh'),
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: axis == Axis.vertical ? 188 : 320,
                height: 420,
                child: _PanelHost(
                  text: text,
                  axis: axis,
                  withActions: withActions,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    if (settle) await tester.pumpAndSettle();
  }

  Future<void> press(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle(
      const Duration(milliseconds: 100),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 4),
    );
  }

  testWidgets(
    'the first menu action opens AI translation and highlighting alone sends nothing',
    (tester) async {
      await pumpPanel(tester, withActions: true);
      expect(requests, isEmpty);
      expect(find.text('AI 翻译'), findsOneWidget);
      expect(
        tester.getTopLeft(key('selection-translate')).dx,
        lessThan(tester.getTopLeft(find.byIcon(Icons.headphones)).dx),
      );
      await press(tester, key('selection-translate'));
      expect(requests, hasLength(1));
      expect(find.text('译文 1'), findsOneWidget);
      await press(tester, key('selection-translate'));
      expect(find.byType(TranslationMenu), findsNothing);
    },
  );

  testWidgets(
    'permission, language, context and prompt changes refresh the same selection',
    (tester) async {
      Prefs().setShowHint(HintKey.aiDataSharingConsent, true);
      await pumpPanel(tester);
      expect(requests, isEmpty);
      await press(tester, key('translate-consent'));
      expect(requests.single, isNot(contains('river context')));
      await press(tester, key('translate-to'));
      expect(key('translate-to-LangListEnum.auto'), findsNothing);
      await press(tester, key('translate-to-LangListEnum.english'));
      expect(requests, hasLength(2));
      expect(requests.last, contains('English'));
      await press(tester, key('translate-scope'));
      await press(tester, key('translate-scope-TranslationScope.nearby'));
      expect(requests.last, contains('river context'));
      expect(Prefs().translateWithContext, isFalse);
      await press(tester, key('translate-prompt'));
      await tester.enterText(key('selection-prompt-input'), '保持原文的语气');
      await press(tester, find.text('保存'));
      expect(requests, hasLength(4));
      expect(requests.last, contains('保持原文的语气'));
      expect(requests.last, contains('on the bank'));
      expect(find.text('译文 4'), findsOneWidget);
    },
  );

  testWidgets('disabled provider never falls back or transmits the passage', (
    tester,
  ) async {
    Prefs().saveAiProviders([
      provider.copyWith(enabled: false),
      provider.copyWith(id: 'other'),
    ]);
    await pumpPanel(tester, axis: Axis.vertical);
    expect(key('translate-configure'), findsOneWidget);
    expect(requests, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('replacing the passage cancels the previous stream', (
    tester,
  ) async {
    final old = StreamController<String>();
    addTearDown(() {
      unawaited(old.close());
    });
    generate = (_, messages) {
      requests.add(messages.last.contentAsString);
      return requests.length == 1 ? old.stream : Stream.value('新的译文');
    };
    await pumpPanel(tester, settle: false);
    expect(old.hasListener, isTrue);
    old.add('旧的译文');
    await tester.pump();
    await pumpPanel(tester, text: 'second');
    expect(old.hasListener, isFalse);
    expect(requests, hasLength(2));
    expect(find.text('新的译文'), findsOneWidget);
    expect(find.text('旧的译文'), findsNothing);
  });

  testWidgets(
    'error offers a retry without displaying the underlying response',
    (tester) async {
      var attempts = 0;
      generate = (_, _) => ++attempts == 1
          ? Stream.error(Exception('private-details'))
          : Stream.value('ok');
      await pumpPanel(tester);
      expect(find.textContaining('private-details'), findsNothing);
      await press(tester, find.text('重试'));
      expect(find.text('ok'), findsOneWidget);
      expect(attempts, 2);
    },
  );
}

class _LoopbackOverrides extends HttpOverrides {}

class _PanelHost extends StatefulWidget {
  const _PanelHost({
    required this.text,
    required this.axis,
    required this.withActions,
  });
  final String text;
  final Axis axis;
  final bool withActions;
  @override
  State<_PanelHost> createState() => _PanelHostState();
}

class _PanelHostState extends State<_PanelHost> {
  var open = false;
  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (widget.withActions)
          Row(
            children: [
              ExcerptMenu(
                annoCfi: 'cfi',
                annoContent: widget.text,
                onClose: () {},
                footnote: true,
                decoration: const BoxDecoration(),
                toggleTranslationMenu: () => setState(() => open = !open),
                toggleSearchMenu: ({show, query}) {},
                axis: Axis.horizontal,
                reverse: false,
              ),
            ],
          ),
        if (open || !widget.withActions)
          Flexible(
            child: TranslationMenu(
              content: widget.text,
              contextText: 'river context',
              axis: widget.axis,
              decoration: const BoxDecoration(),
            ),
          ),
      ],
    );
  }
}
