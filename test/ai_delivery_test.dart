import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/enums/hint_key.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/main.dart' show navigatorKey;
import 'package:anx_reader/models/ai_quick_prompt_chip.dart';
import 'package:anx_reader/widgets/ai/ai_chat_stream.dart';
import 'package:anx_reader/widgets/voice/recording.dart';
import 'package:flutter/material.dart';
import 'package:anx_reader/models/ai_provider.dart';
import 'package:anx_reader/providers/ai_chat.dart';
import 'package:anx_reader/providers/ai_history.dart';
import 'package:anx_reader/service/ai/ai_history.dart';
import 'package:anx_reader/service/reading/reading_session.dart';
import 'package:anx_reader/service/ai/hosted_search.dart';
import 'package:anx_reader/service/ai/langchain_runner.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:langchain/langchain.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _History extends AiHistoryNotifier {
  @override
  Future<List<AiChatHistoryEntry>> build() async => [];
  @override
  Future<void> upsert(AiChatHistoryEntry entry) async {
    state = AsyncData([entry]);
  }
}

class _Model extends FakeChatModel {
  _Model() : super(responses: ['done']);
  int attempts = 0, closed = 0;
  @override
  Stream<ChatResult> stream(
    PromptValue input, {
    FakeChatModelOptions? options,
  }) {
    attempts++;
    if (closed != 0) throw StateError('late request');
    if (attempts > 1) return super.stream(input, options: options);
    return Stream.value(
      const ChatResult(
        id: 'call',
        output: AIChatMessage(
          content: '',
          toolCalls: [
            AIChatMessageToolCall(
              id: '1',
              name: 'lookup',
              argumentsRaw: '{"id":1}',
              arguments: {'id': 1},
            ),
          ],
        ),
        finishReason: FinishReason.stop,
        metadata: {},
        usage: LanguageModelUsage(),
      ),
    );
  }

  @override
  void close() {
    closed++;
  }
}

class _Cache extends PathProviderPlatform {
  final String directory;
  _Cache(this.directory);
  @override
  Future<String?> getApplicationCachePath() async => directory;
}

const alice = AiProvider(
  id: 'A',
  title: 'A',
  url: 'https://alpha.invalid/v1/chat/completions',
  protocol: AiProtocol.openai,
  model: 'model-a',
  apiKeys: [AiApiKey(id: 'a', key: 'a-key')],
);
const bob = AiProvider(
  id: 'B',
  title: 'B',
  url: 'https://beta.invalid/v1/chat/completions',
  protocol: AiProtocol.openai,
  model: 'model-b',
  apiKeys: [AiApiKey(id: 'b', key: 'b-key')],
);

AiChatHistoryEntry oldSession() => AiChatHistoryEntry(
  id: 'old',
  serviceId: alice.id,
  model: alice.model,
  createdAt: 1,
  updatedAt: 1,
  completed: true,
  messages: [
    ChatMessage.humanText('Secret Book B'),
    ChatMessage.ai('PRIVATE-NOTE'),
    ChatMessage.tool(toolCallId: 'old-tool', content: 'TOOL-DATA'),
  ],
);

http.Response answer(String text) {
  final chunk = jsonEncode({
    'object': 'chat.completion.chunk',
    'created': 1,
    'id': 'stream',
    'model': 'local',
    'choices': [
      {
        'index': 0,
        'delta': {'role': 'assistant', 'content': text},
        'finish_reason': 'stop',
      },
    ],
  });
  return http.Response.bytes(
    utf8.encode('data: $chunk\n\ndata: [DONE]\n\n'),
    200,
    headers: {'content-type': 'text/event-stream'},
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final missing in [false, true]) {
    testWidgets(
      'chat preview and long press only draft, missing model=$missing',
      (tester) async {
        SharedPreferences.setMockInitialValues({'aiRpm': 0});
        await Prefs().initPrefs();
        Prefs().setShowHint(HintKey.aiDataSharingConsent, false);
        Prefs().saveAiProviders([
          alice,
          missing ? bob.copyWith(model: '') : bob,
        ]);
        Prefs().selectedAiService = bob.id;
        final key = GlobalKey<AiChatStreamState>();
        final sent = <http.Request>[];
        await http.runWithClient(
          () async {
            await tester.pumpWidget(
              ProviderScope(
                overrides: [aiHistoryProvider.overrideWith(_History.new)],
                child: MaterialApp(
                  navigatorKey: navigatorKey,
                  locale: const Locale('zh'),
                  localizationsDelegates: L10n.localizationsDelegates,
                  supportedLocales: L10n.supportedLocales,
                  home: AiChatStream(
                    key: key,
                    quickPromptChips: const [
                      AiQuickPromptChip(
                        icon: Icons.book,
                        label: 'draft example',
                        prompt: 'why',
                      ),
                    ],
                  ),
                ),
              ),
            );
            await tester.pumpAndSettle();
            final view = key.currentState!;
            view.inputController.text = 'my draft';
            view.attachSelection('Book A');
            await tester.pumpAndSettle();
            expect(view.inputController.text, 'my draft\n\nBook A');
            await tester.ensureVisible(find.text('draft example').first);
            await tester.longPress(find.text('draft example').first);
            await tester.pumpAndSettle();
            expect(sent, isEmpty);
            expect(view.inputController.text, 'why my draft\n\nBook A');
            if (missing) {
              expect(find.byType(DictationButton), findsNothing);
              expect(
                tester
                    .widget<IconButton>(
                      find.widgetWithIcon(IconButton, Icons.send),
                    )
                    .onPressed,
                isNull,
              );
            } else {
              expect(
                find.textContaining('https://beta.invalid'),
                findsOneWidget,
              );
              expect(
                find.textContaining('https://alpha.invalid'),
                findsNothing,
              );
              expect(find.byIcon(Icons.build_outlined), findsNothing);
              await tester.tap(find.byIcon(Icons.send));
              await tester.pumpAndSettle();
              expect(sent.single.url.host, 'beta.invalid');
              expect(
                jsonDecode(sent.single.body)['messages'].single['content'],
                'why my draft\n\nBook A',
              );
            }
            await tester.pumpWidget(const SizedBox());
          },
          () => MockClient((request) async {
            sent.add(request);
            return answer('test');
          }),
        );
      },
    );
  }
  for (final phase in ['before', 'during', 'after', 'failed', 'success']) {
    test('tool boundary $phase: count model attempts and releases', () async {
      final model = _Model();
      final runner = CancelableLangchainRunner();
      final started = Completer<void>(), late = Completer<String>();
      var calls = 0;
      final tool = Tool.fromFunction<int, String>(
        name: 'lookup',
        description: 'Read fixture',
        inputJsonSchema: const {
          'type': 'object',
          'properties': {
            'id': {'type': 'integer'},
          },
        },
        getInputFromJson: (data) => data['id'] as int,
        func: (input) async {
          calls++;
          started.complete();
          if (phase == 'during') return late.future;
          if (phase == 'failed') {
            return '{"status":"error","message":"fixture fault"}';
          }
          return 'TOOL-DATA';
        },
      );
      final output = runner
          .streamAgent(
            model: model,
            tools: [tool],
            history: const [],
            input: 'hello',
          )
          .map((value) {
            if (phase == 'before' && value.contains("status='pending'") ||
                phase == 'after' && value.contains("status='success'")) {
              runner.cancel();
            }
            return value;
          })
          .toList();
      if (phase == 'during') {
        await started.future.timeout(const Duration(seconds: 2));
        runner.cancel();
        await output.timeout(const Duration(seconds: 1));
        late.complete('late result');
      }
      if (phase == 'failed') {
        await expectLater(output, throwsStateError);
      } else {
        await output;
      }
      runner.cancel();
      await Future<void>.delayed(const Duration(milliseconds: 15));
      expect(calls, phase == 'before' ? 0 : 1);
      expect(model.attempts, phase == 'success' ? 2 : 1);
      expect(model.closed, 1);
    });
  }
  group('request and persistence', () {
    late Directory temp;
    late ProviderContainer container;
    late AiChat chat;

    setUp(() async {
      SharedPreferences.setMockInitialValues({'aiRpm': 0});
      await Prefs().initPrefs();
      Prefs().saveAiProviders([alice, bob]);
      Prefs().selectedAiService = bob.id;
      temp = await Directory.systemTemp.createTemp('isolated-chat-');
      final original = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _Cache(temp.path);
      addTearDown(() async {
        container.dispose();
        PathProviderPlatform.instance = original;
        await temp.delete(recursive: true);
      });
      container = ProviderContainer();
      await container.read(aiHistoryProvider.future);
      chat = container.read(aiChatProvider.notifier);
    });
    test('validated selection keeps its own recipient and locator after restart and refuses a different version before send', () async {
      final file = await File('${temp.path}/first.epub')
          .writeAsString('edition-a');
      final other = await File('${temp.path}/other.epub')
          .writeAsString('edition-b');
      ReadingSession session(File file) => ReadingSession(
        file,
        (_) async => {
          'index': 0,
          'cfi': 'epubcfi(/6/2!/4/4,/1:0,/1:4)',
          'text': 'line',
          'start': 4,
          'end': 8,
          'total': 10,
        },
        () => true,
      );
      final original = session(file);
      final quote = await original.read(index: 0, start: 4);
      int sent = 0;
      await http.runWithClient(
        () async {
          Future<void> send(SourceReader reader) => chat
              .sendMessageStream(
                'why?\n\nline',
                null,
                false,
                delivery: ChatDelivery(
                  alice,
                  selection: true,
                  reader: reader,
                  quotes: [quote],
                ),
              )
              .drain<void>();
          await send(original);
          final history = (await AiHistoryStore.readHistory()).single;
          final origin = history.origins.single;
          expect(origin.index, 1);
          expect(origin.recipient, contains(alice.model));
          expect(origin.service, alice.id);
          expect(await original.matches(origin.quotes.single), isTrue);
          expect(await session(other).matches(origin.quotes.single), isFalse);
          await expectLater(send(session(other)), throwsStateError);
        },
        () => MockClient((request) async {
          sent++;
          expect(request.body, isNot(contains(quote.version)));
          expect(request.body, isNot(contains(quote.cfi)));
          return answer('done');
        }),
      );
      expect(sent, 1);
    });
    test('two recipients see exactly the composed draft, never the prior book or tools', () async {
      final sent = <http.Request>[];
      chat.loadHistoryEntry(oldSession());
      await http.runWithClient(
        () async {
          for (final provider in [alice, bob]) {
            final plan = ChatDelivery(provider, selection: provider == alice);
            final message = provider == alice
                ? 'draft\n\nBook A selection'
                : 'new question';
            await chat
                .sendMessageStream(message, null, false, delivery: plan)
                .drain<void>();
            final request = sent.last;
            expect(plan.preview, contains(request.url.origin));
            expect(plan.preview, contains(provider.model));
            expect(
              request.headers['authorization'],
              'Bearer ${provider.currentApiKey}',
            );
            final body = jsonDecode(utf8.decode(request.bodyBytes));
            expect(body['model'], provider.model);
            expect(body['messages'], [
              {'role': 'user', 'content': message},
            ]);
            expect(body['tools'], isNull);
            expect(request.body, isNot(contains('PRIVATE-NOTE')));
            expect(request.body, isNot(contains('TOOL-DATA')));
          }
        },
        () => MockClient((request) async {
          sent.add(request);
          return answer('done');
        }),
      );
      expect(sent, hasLength(2));
      expect(
        (await AiHistoryStore.readHistory()).every((e) => e.completed),
        true,
      );
      expect(
        () => ChatDelivery(alice, selection: true, tools: ['notes_search']),
        throwsStateError,
      );
      expect(
        () => ChatDelivery(
          alice,
          mode: SearchMode.standard,
          tools: ['notes_search'],
        ),
        throwsStateError,
      );
      expect(() => ChatDelivery(alice.copyWith(model: '')), throwsStateError);
    });
    for (final action in ['stop', 'clear', 'delete', 'switch']) {
      test(
        '$action while awaiting a provider ignores late bytes, including after restart',
        () async {
          final started = Completer<void>();
          final response = Completer<http.Response>();
          int sent = 0;
          await http.runWithClient(
            () async {
              final output = chat
                  .sendMessageStream(
                    'queued',
                    null,
                    false,
                    delivery: ChatDelivery(alice),
                  )
                  .toList();
              await started.future.timeout(const Duration(seconds: 2));
              final history = container.read(aiHistoryProvider.notifier);
              switch (action) {
                case 'stop':
                  chat.stop();
                case 'clear':
                  await history.clear();
                case 'delete':
                  await history.remove(chat.currentSessionId()!);
                case 'switch':
                  chat.loadHistoryEntry(oldSession());
              }
              response.complete(answer('LATE'));
              final visible = await output.timeout(const Duration(seconds: 2));
              expect(visible.toString(), isNot(contains('LATE')));
            },
            () => MockClient((request) {
              sent++;
              started.complete();
              return response.future;
            }),
          );
          await Future<void>.delayed(const Duration(milliseconds: 20));
          expect(sent, 1);
          expect(
            container.read(aiChatProvider).requireValue.length,
            action == 'switch' ? 3 : 0,
          );
          final restart = ProviderContainer();
          addTearDown(restart.dispose);
          expect(await restart.read(aiHistoryProvider.future), isEmpty);
        },
      );
    }
    test('clear during streamed output drops the partial reply and late network tail', () async {
      final body = StreamController<List<int>>();
      final received = Completer<void>();
      var requests = 0;
      await http.runWithClient(
        () async {
          final run = chat
              .sendMessageStream(
                'stream',
                null,
                false,
                delivery: ChatDelivery(alice),
              )
              .listen((items) {
                if ((items.last as AIChatMessage).content.contains('PART') &&
                    !received.isCompleted) {
                  received.complete();
                }
              });
          body.add(
            utf8.encode(answer('PART').body.split('data: [DONE]').first),
          );
          await received.future.timeout(const Duration(seconds: 3));
          await container.read(aiHistoryProvider.notifier).clear();
          body.add(answer('TAIL').bodyBytes);
          unawaited(body.close());
          await Future<void>.delayed(const Duration(milliseconds: 20));
          await run.cancel();
        },
        () => MockClient.streaming((request, stream) async {
          requests++;
          await stream.drain<void>();
          return http.StreamedResponse(
            body.stream,
            200,
            request: request,
            headers: {'content-type': 'text/event-stream'},
          );
        }),
      );
      expect(requests, 1);
      expect(container.read(aiChatProvider).requireValue, isEmpty);
      expect(await AiHistoryStore.readHistory(), isEmpty);
    });
    test('failure is never recorded as a completed reply', () async {
      await http.runWithClient(
        () async {
          await expectLater(
            chat
                .sendMessageStream(
                  'test',
                  null,
                  false,
                  delivery: ChatDelivery(alice),
                )
                .toList(),
            throwsA(anything),
          );
        },
        () => MockClient(
          (_) async => http.Response(
            '{"error":{"message":"refused","type":"test"}}',
            403,
          ),
        ),
      );
      expect((await AiHistoryStore.readHistory()).single.completed, false);
    });
    test(
      'a queued obsolete writer cannot recreate a deleted session',
      () async {
        var active = true;
        final event = AiChatHistoryEntry(
          id: 'race',
          serviceId: 'A',
          model: 'm',
          createdAt: 1,
          updatedAt: 1,
          completed: true,
          messages: [ChatMessage.ai('text')],
          isCurrent: () => active,
        );
        final queued = AiHistoryStore.upsertEntry(event);
        active = false;
        await AiHistoryStore.clear();
        await queued;
        await AiHistoryStore.upsertEntry(event);
        expect(await AiHistoryStore.readHistory(), isEmpty);
      },
    );
  });
}
