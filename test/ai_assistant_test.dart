import 'package:anx_reader/service/ai/model_gateway.dart';

import 'dart:async';
import 'dart:convert';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/enums/ai_reasoning_effort.dart';
import 'package:anx_reader/enums/hint_key.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/main.dart' show navigatorKey;
import 'package:anx_reader/models/ai_provider.dart';
import 'package:anx_reader/providers/ai_history.dart';
import 'package:anx_reader/providers/ai_providers.dart';
import 'package:anx_reader/service/ai/ai_endpoint.dart';
import 'package:anx_reader/service/ai/ai_history.dart';
import 'package:anx_reader/service/ai/ai_model_service.dart';
import 'package:anx_reader/service/ai/custom_ai_keys.dart';
import 'package:anx_reader/service/ai/index.dart';
import 'package:anx_reader/service/ai/model_reasoning.dart';
import 'package:anx_reader/service/ai/privacy.dart';
import 'package:anx_reader/widgets/ai/ai_chat_stream.dart';
import 'package:anx_reader/widgets/common/reader_component_theme.dart';
import 'package:anx_reader_ui/anx_ui.dart' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:langchain_core/chat_models.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'ai_delivery_test.dart' show alice;
import 'vault_session_test.dart' show TestStore;
import 'ai_permissions.dart';

class _History extends AiHistoryNotifier {
  @override
  Future<List<AiChatHistoryEntry>> build() async => [];
  @override
  Future<void> upsert(AiChatHistoryEntry entry) async {
    state = AsyncData([entry]);
  }
}

http.Response _reply() => http.Response.bytes(
  utf8.encode(
    'event: response.output_text.delta\n'
    'data: {"type":"response.output_text.delta","sequence_number":1,"item_id":"msg_1","output_index":0,"content_index":0,"delta":"ack","logprobs":[]}\n\n'
    'event: response.completed\n'
    'data: {"type":"response.completed","sequence_number":2,"response":{"id":"resp_1","object":"response","created_at":1,"status":"completed","model":"model-a","output":[{"id":"msg_1","type":"message","status":"completed","role":"assistant","content":[{"type":"output_text","text":"ack","annotations":[]}]}]}}\n\n',
  ),
  200,
  headers: {'content-type': 'text/event-stream'},
);

http.Response _toolCall() {
  final call = {
    'id': 'fc_1',
    'type': 'function_call',
    'call_id': 'call_1',
    'name': 'calculator',
    'arguments': '{"expression":"21+21"}',
    'status': 'completed',
  };
  final events = [
    {
      'type': 'response.output_item.added',
      'output_index': 0,
      'sequence_number': 1,
      'item': {...call, 'arguments': '', 'status': 'in_progress'},
    },
    {
      'type': 'response.function_call_arguments.delta',
      'output_index': 0,
      'item_id': 'fc_1',
      'delta': call['arguments'],
      'sequence_number': 2,
    },
    {
      'type': 'response.completed',
      'sequence_number': 3,
      'response': {
        'id': 'resp_1',
        'object': 'response',
        'created_at': 1,
        'status': 'completed',
        'output': [call],
      },
    },
  ];
  return http.Response.bytes(
    utf8.encode(
      events
          .map(
            (item) => 'event: ${item['type']}\ndata: ${jsonEncode(item)}\n\n',
          )
          .join(),
    ),
    200,
    headers: {'content-type': 'text/event-stream'},
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final original = CustomAiKeys.device;
  final provider = alice.copyWith(
    id: '${customAiPrefix}gateway',
    title: '本地服务',
    url: 'https://gateway.invalid:8080/root/v1/chat/completions?route=abc',
  );
  setUp(() async {
    SharedPreferences.setMockInitialValues({'aiRpm': 0});
    await Prefs().initPrefs();
    Prefs().setShowHint(HintKey.aiDataSharingConsent, false);
    CustomAiKeys.device = CustomAiKeys(TestStore());
    await CustomAiKeys.device.save(provider);
    Prefs().saveAiProviders([provider]);
    Prefs().selectedAiService = provider.id;
  });
  tearDown(() => CustomAiKeys.device = original);

  test('standard routes switch only at the end of the path and round-trip with the query', () {
    final url = AiEndpoint.changeProtocol(
      provider.url,
      AiProtocol.openai,
      AiProtocol.responses,
    );
    expect(url, 'https://gateway.invalid:8080/root/v1/responses?route=abc');
    expect(
      AiEndpoint.changeProtocol(url, AiProtocol.responses, AiProtocol.claude),
      'https://gateway.invalid:8080/root/v1/messages?route=abc',
    );
    expect(
      AiEndpoint.changeProtocol(url, AiProtocol.responses, AiProtocol.openai),
      provider.url,
    );
    expect(
      () => AiEndpoint.parse(url, AiProtocol.openai),
      throwsFormatException,
    );
    expect(
      AiEndpoint.parse(url, AiProtocol.responses).models.toString(),
      'https://gateway.invalid:8080/root/v1/models?route=abc',
    );
    for (final format in AiProtocol.values) {
      expect(
        AiProvider.fromJson(provider.copyWith(protocol: format).toJson())
            .protocol,
        format,
      );
    }
  });

  for (final exact in [true, false]) {
    test(
      'Responses stream uses input, tools-compatible format and nested effort (exact $exact)',
      () async {
        final endpoint = AiEndpoint.parse(
          exact
              ? 'https://gateway.invalid:8080/custom/invoke?rev=2'
              : 'https://gateway.invalid/root/v1',
          AiProtocol.responses,
          exact: exact,
        );
        expect(
          endpoint.request.path,
          exact ? '/custom/invoke' : '/root/v1/responses',
        );
        final p = provider
            .copyWith(
              protocol: AiProtocol.responses,
              url: endpoint.request.toString(),
            )
            .chooseEffort(AiReasoningEffort.high);
        final calls = <http.Request>[];
        await http.runWithClient(
          () async {
            expect(
              await fetchAiModels(
                url: p.url,
                protocol: p.protocol,
                apiKey: p.currentApiKey!,
                exact: true,
              ),
              ['model-a'],
            );
            expect(
              await aiGenerateStream(
                [ChatMessage.humanText('hello')],
                grant: ReadingGrant.input,
                recipient: p,
              ).last,
              'ack',
            );
          },
          () => MockClient((request) async {
            calls.add(request);
            return request.method == 'GET'
                ? http.Response('{"data":[{"id":"model-a"}]}', 200)
                : _reply();
          }),
        );
        expect(calls.map((call) => call.url), [
          endpoint.models,
          endpoint.request,
        ]);
        for (final call in calls) {
          expect(call.followRedirects, isFalse);
          expect(call.headers['authorization'], 'Bearer ${p.currentApiKey}');
        }
        final body = jsonDecode(calls.last.body);
        expect(body['input'].toString(), contains('hello'));
        expect(body['messages'], isNull);
        expect(body['store'], isFalse);
        expect(body['model'], p.model);
        expect(body['stream'], isTrue);
        expect(body['reasoning'], {'effort': 'high'});
        expect(body['reasoning_effort'], isNull);
      },
    );
  }

  Future<ProviderContainer> mount(
    WidgetTester tester,
    AiChatStream chat, {
    bool useReaderTheme = false,
  }) async {
    final container = ProviderContainer(
      overrides: [aiHistoryProvider.overrideWith(_History.new)],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          navigatorKey: navigatorKey,
          locale: const Locale('zh'),
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          builder: useReaderTheme
              ? (context, child) => ListenableBuilder(
                    listenable: Prefs(),
                    builder: (context, _) => ReaderComponentTheme(
                      ink: Prefs().eInkMode,
                      highMaterial: Prefs().componentHighMaterial,
                      child: child!,
                    ),
                  )
              : null,
          home: chat,
        ),
      ),
    );
    await tester.pumpAndSettle();
    return container;
  }

  Finder byId(String id) => find.byKey(ValueKey(id));
  Future<void> tap(WidgetTester tester, String id) async {
    await tester.ensureVisible(byId(id));
    await tester.pumpAndSettle();
    await tester.tap(byId(id));
    await tester.pumpAndSettle();
  }

  testWidgets(
    'changing reader materials preserves the draft and never submits it',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 640);
      addTearDown(tester.view.reset);
      final key = GlobalKey<AiChatStreamState>();
      final container = await mount(
        tester, AiChatStream(key: key, reading: true), useReaderTheme: true,
      );
      final input = byId('chat-input');
      await tester.enterText(input, '保留我的草稿');
      for (final display in [ui.Display.liquid, ui.Display.soft, ui.Display.ink]) {
        if (display == ui.Display.soft) Prefs().componentHighMaterial = false;
        if (display == ui.Display.ink) Prefs().eInkMode = true;
        await tester.pumpAndSettle();
        final style = ui.AnxTheme.of(tester.element(input));
        expect(style.display, display);
        if (display == ui.Display.ink) expect(style.motion, isFalse);
        expect(key.currentState!.inputController.text, '保留我的草稿');
        expect(byId('chat-send').hitTestable(), findsOneWidget);
        expect(container.read(aiHistoryProvider).value, isEmpty);
      }
    },
  );

  testWidgets(
    'Responses submits exactly one complete approved tool call then its result',
    (tester) async {
      final p = provider.copyWith(
        protocol: AiProtocol.responses,
        url: 'https://gateway.invalid:8080/custom/run?version=beta',
      );
      await CustomAiKeys.device.save(p);
      Prefs().saveAiProviders([p]);
      await Prefs().saveChatTools(p, ['calculator']);
      final calls = <Map<String, dynamic>>[];
      await http.runWithClient(
        () async {
          await mount(tester, const AiChatStream());
          await tester.enterText(byId('chat-input'), '21+21');
          await tester.tap(byId('chat-send'));
          for (var i = 0; i < 16; i++) {
            await tester.pump(const Duration(milliseconds: 30));
            if (find.byIcon(Icons.send).evaluate().isNotEmpty) break;
            await tester.runAsync(() => Future<void>.delayed(Duration.zero));
          }
          await tester.pumpAndSettle();
          expect(calls, hasLength(2));
          expect(calls.first['tools'].single['name'], 'calculator');
          expect(calls.last['store'], isFalse);
          final results = (calls.last['input'] as List).where(
            (item) => item['type'] == 'function_call_output',
          );
          expect(results.single['call_id'], 'call_1');
          expect(results.single['output'], contains('42'));
          await tester.pumpWidget(const SizedBox());
        },
        () => MockClient((request) async {
          calls.add(jsonDecode(utf8.decode(request.bodyBytes)));
          return calls.length == 1 ? _toolCall() : _reply();
        }),
      );
    },
  );

  testWidgets(
    'desktop Enter sends only after composing and Stop stays reachable in the bottom pane',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(840, 200));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final pending = Completer<http.Response>();
      var calls = 0;
      await http.runWithClient(
        () async {
          final key = GlobalKey<AiChatStreamState>();
          await mount(tester, AiChatStream(key: key, reading: true));
          await tester.enterText(byId('chat-input'), 'ni');
          final controller = key.currentState!.inputController;
          controller.value = controller.value.copyWith(
            composing: const TextRange(start: 0, end: 2),
          );
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pump();
          expect(calls, 0);
          await tester.enterText(byId('chat-input'), '你好');
          await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
          await tester.pump();
          expect(calls, 0);
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pump();
          expect(calls, 1);
          expect(find.byIcon(Icons.stop).hitTestable(), findsOneWidget);
          await tester.tap(find.byIcon(Icons.stop));
          pending.complete(_reply());
          await tester.pumpAndSettle();
          expect(find.byIcon(Icons.send), findsOneWidget);
          await tester.pumpWidget(const SizedBox());
        },
        () => MockClient((request) {
          calls++;
          return pending.future;
        }),
      );
    },
  );

  testWidgets(
    'choose a format in chat, review and save without losing the draft or transferring grants',
    (tester) async {
      await Prefs().saveChatTools(provider, ['calculator']);
      final key = GlobalKey<AiChatStreamState>();
      final container = await mount(tester, AiChatStream(key: key));
      final registry = container.read(aiProvidersProvider.notifier);
      await tester.enterText(byId('chat-input'), '保留草稿');
      await tap(tester, 'chat-connection');
      await tap(tester, 'chat-protocol');
      for (final format in AiProtocol.chatFormats) {
        expect(
          tester
              .widget<CheckedPopupMenuItem<AiProtocol>>(
                byId('protocol-${format.code}'),
              )
              .checked,
          format == AiProtocol.openai,
        );
      }
      await tap(tester, 'protocol-responses');
      expect(registry.getSelectedProvider()!.protocol, AiProtocol.openai);
      expect(find.text('Responses'), findsOneWidget);
      expect(
        tester.widget<CheckboxListTile>(byId('reuse-format-key')).value,
        isFalse,
      );
      await tap(tester, 'reuse-format-key');
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      final saved = registry.getSelectedProvider()!;
      expect(saved.protocol, AiProtocol.responses);
      expect(
        saved.url,
        'https://gateway.invalid:8080/root/v1/responses?route=abc',
      );
      expect(saved.currentApiKey, provider.currentApiKey);
      expect(Prefs().approvedChatTools(saved), isEmpty);
      expect(key.currentState!.inputController.text, '保留草稿');
      expect(container.read(aiHistoryProvider).value, isEmpty);
      container.invalidate(aiProvidersProvider);
      expect(
        container
            .read(aiProvidersProvider.notifier)
            .getSelectedProvider()!
            .protocol,
        AiProtocol.responses,
      );
    },
  );

  testWidgets(
    'library task requests the right permission, drafts and waits for explicit one-time approval',
    (tester) async {
      final key = GlobalKey<AiChatStreamState>();
      final container = await mount(tester, AiChatStream(key: key));
      expect(find.text('总结本章内容'), findsNothing);
      await tester.tap(find.text('查找笔记'));
      await tester.pumpAndSettle();
      expect(key.currentState!.inputController.text, contains('笔记'));
      expect(tester.widget<IconButton>(byId('chat-send')).onPressed, isNull);
      expect(tester.widget<Text>(byId('chat-recipient')).data, contains('笔记'));
      await Prefs().saveAiPrivacy({AiData.notes});
      await tester.pumpAndSettle();
      expect(tester.widget<IconButton>(byId('chat-send')).onPressed, isNull);
      await tap(tester, 'chat-scope');
      expect(
        tester.widget<CheckboxListTile>(byId('tool-notes_search')).value,
        isTrue,
      );
      await tap(tester, 'tools-once');
      expect(tester.widget<IconButton>(byId('chat-send')).onPressed, isNotNull);
      expect(Prefs().approvedChatTools(provider), isEmpty);
      expect(container.read(aiHistoryProvider).value, isEmpty);
    },
  );

  testWidgets(
    'privacy links in chat and the tool dialog keep the draft without approval',
    (tester) async {
      final key = GlobalKey<AiChatStreamState>();
      final container = await mount(tester, AiChatStream(key: key));
      await tester.tap(find.text('回顾阅读'));
      await tester.pumpAndSettle();
      final draft = key.currentState!.inputController.text;
      final status = tester.widget<Text>(byId('chat-recipient')).data!;
      expect(status, contains('阅读信息总开关'));
      expect(status, contains('进度、阅读时长、历史和统计分析'));
      await tap(tester, 'chat-scope');
      expect(byId('privacy-readingInfo').hitTestable(), findsOneWidget);
      await tap(tester, 'privacy-readingInfo');
      expect(byId('privacy-use-activity').hitTestable(), findsOneWidget);
      await tap(tester, 'privacy-use-activity');
      await tap(tester, 'privacy-tool-return');
      expect(tester.widget<IconButton>(byId('chat-send')).onPressed, isNull);
      await tap(tester, 'chat-tools');
      await tap(tester, 'tool-calculator');
      await tap(tester, 'tool-locked-notes_search');
      expect(byId('privacy-notes').hitTestable(), findsOneWidget);
      await tap(tester, 'privacy-notes');
      await tap(tester, 'privacy-tool-return');
      expect(
        tester.widget<CheckboxListTile>(byId('tool-calculator')).value,
        isTrue,
      );
      expect(
        tester.widget<CheckboxListTile>(byId('tool-notes_search')).value,
        isFalse,
      );
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(key.currentState!.inputController.text, draft);
      expect(Prefs().approvedChatTools(provider), isEmpty);
      expect(container.read(aiHistoryProvider).value, isEmpty);
      expect(tester.widget<IconButton>(byId('chat-send')).onPressed, isNull);
    },
  );

  testWidgets(
    'disabled tool links directly to its switch and keeps the task draft',
    (tester) async {
      await Prefs().saveAiPrivacy({AiData.notes});
      Prefs().enabledAiToolIds = ['calculator'];
      final key = GlobalKey<AiChatStreamState>();
      await mount(tester, AiChatStream(key: key));
      await tester.tap(find.text('查找笔记'));
      await tester.pumpAndSettle();
      final draft = key.currentState!.inputController.text;
      await tap(tester, 'chat-scope');
      final target = find.byWidgetPredicate(
        (w) => w.key.toString().contains('setting-match-'),
      );
      expect(target, findsOneWidget);
      expect(
        tester
            .getRect(target)
            .overlaps(tester.getRect(find.byType(Scaffold).last)),
        isTrue,
      );
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(key.currentState!.inputController.text, draft);
      expect(tester.widget<IconButton>(byId('chat-send')).onPressed, isNull);
    },
  );

  testWidgets(
    'compact controls stay live and a shortcut returns to the input',
    (tester) async {
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.binding.setSurfaceSize(const Size(300, 640));
      final key = GlobalKey<AiChatStreamState>();
      await mount(tester, AiChatStream(key: key));
      await tap(tester, 'chat-options');
      await tap(tester, 'model-effort');
      await tap(tester, 'effort-high');
      if (byId('chat-prompts').evaluate().isEmpty) {
        await tap(tester, 'chat-options');
      }
      expect(find.textContaining('高'), findsWidgets);
      await tap(tester, 'chat-prompts');
      await tester.tap(find.text('查找笔记').last);
      await tester.pumpAndSettle();
      expect(key.currentState!.inputController.text, contains('笔记'));
      expect(byId('chat-input').hitTestable(), findsOneWidget);
      expect(byId('chat-prompts'), findsNothing);
    },
  );

  testWidgets(
    'reader tasks adapt to selection and keep controls reachable in both minimum split sizes',
    (tester) async {
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await Prefs().saveAiPrivacy(AiData.values.toSet());
      await allowUses({AiExtra.activity, AiExtra.chapters});
      final key = GlobalKey<AiChatStreamState>();
      await mount(
        tester,
        AiChatStream(
          key: key,
          reading: true,
          trailing: [
            IconButton(
              onPressed: () {},
              icon: const Icon(Icons.arrow_downward),
            ),
            IconButton(onPressed: () {}, icon: const Icon(Icons.close)),
          ],
        ),
      );
      expect(find.text('回顾阅读'), findsNothing);
      await tester.tap(find.text('总结本章内容'));
      await tester.pumpAndSettle();
      expect(tester.widget<Text>(byId('chat-recipient')).data, contains('章节'));
      for (final size in [
        const Size(240, 640),
        const Size(840, 200),
        const Size(240, 200),
      ]) {
        await tester.binding.setSurfaceSize(size);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(byId('chat-input').hitTestable(), findsOneWidget);
        expect(byId('chat-send').hitTestable(), findsOneWidget);
        expect(byId('chat-connection').hitTestable(), findsOneWidget);
      }
      await tester.binding.setSurfaceSize(const Size(360, 680));
      await tester.enterText(byId('chat-input'), '');
      key.currentState!.attachSelection('原文');
      await tester.pumpAndSettle();
      expect(find.text('总结本章内容'), findsNothing);
      await tester.tap(find.text('解释'));
      await tester.pumpAndSettle();
      expect(key.currentState!.inputController.text, endsWith('原文'));
      expect(byId('chat-tools'), findsNothing);
    },
  );
}
