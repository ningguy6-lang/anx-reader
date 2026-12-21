import 'dart:convert';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/enums/ai_reasoning_effort.dart';
import 'package:anx_reader/service/ai/model_reasoning.dart';
import 'package:anx_reader/models/ai_provider.dart';
import 'package:anx_reader/page/settings_page/ai_provider_detail_page.dart';
import 'package:anx_reader/page/settings_page/ai_provider_list_page.dart';
import 'package:anx_reader/providers/ai_providers.dart';
import 'package:anx_reader/service/ai/ai_endpoint.dart';
import 'package:anx_reader/service/ai/ai_services.dart';
import 'package:anx_reader/service/ai/ai_model_service.dart';
import 'package:anx_reader/service/ai/ai_request_failure.dart';
import 'package:anx_reader/service/ai/custom_ai_keys.dart';
import 'package:anx_reader/service/ai/index.dart';
import 'package:anx_reader/service/ai/model_gateway.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:langchain_core/chat_models.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'ai_delivery_test.dart' show alice, answer;
import 'vault_session_test.dart' show TestStore;

http.Response _claude() => http.Response.bytes(
  utf8.encode(
    [
          '{"type":"message_start","message":{"id":"msg_1","type":"message","role":"assistant","model":"claude-test","content":[],"stop_reason":null,"stop_sequence":null,"usage":{"input_tokens":1,"output_tokens":0}}}',
          '{"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}',
          '{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"ack"}}',
          '{"type":"content_block_stop","index":0}',
          '{"type":"message_delta","delta":{"stop_reason":"end_turn","stop_sequence":null},"usage":{"output_tokens":1}}',
          '{"type":"message_stop"}',
        ]
        .map((data) => 'event: ${jsonDecode(data)['type']}\ndata: $data\n\n')
        .join(),
  ),
  200,
  headers: {'content-type': 'text/event-stream'},
);

AiProvider _profile(AiProtocol protocol, String endpoint) => AiProvider(
  id: '$customAiPrefix${protocol.name}',
  title: 'Custom ${protocol.name}',
  protocol: protocol,
  model: '${protocol.name}-test',
  apiKeys: [AiApiKey(id: 'key', key: '${protocol.name}-secret')],
  url: endpoint,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late TestStore store;
  final previous = CustomAiKeys.device;

  setUp(() async {
    SharedPreferences.setMockInitialValues({'aiRpm': 0});
    await Prefs().initPrefs();
    Prefs().saveAiProviders([alice]);
    Prefs().selectedAiService = alice.id;
    store = TestStore();
    CustomAiKeys.device = CustomAiKeys(store);
  });
  tearDown(() => CustomAiKeys.device = previous);

  const zhipuBase = 'https://open.bigmodel.cn/api/paas/v4';
  const zhipuChat = '$zhipuBase/chat/completions';

  testWidgets(
    'Zhipu stays between DeepSeek and OpenRouter before and after setup',
    (tester) async {
      Prefs().saveAiProviders([]);
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final registry = container.read(aiProvidersProvider.notifier);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            locale: Locale('zh'),
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: AiProviderListPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      void checkRow(String title, {required bool configured}) {
        expect(find.bySubtype<FilledButton>(), findsNWidgets(2));
        final row = find.widgetWithText(ListTile, title);
        expect(row, findsOneWidget);
        final titles = tester
            .widgetList<ListTile>(find.byType(ListTile))
            .map((tile) => (tile.title as Text).data)
            .skipWhile((name) => name != 'DeepSeek')
            .take(3);
        expect(titles, ['DeepSeek', title, 'OpenRouter']);
        Finder withinRow(Finder target) =>
            find.descendant(of: row, matching: target);
        expect(
          withinRow(find.image(const AssetImage('assets/images/zhipu.png'))),
          findsOneWidget,
        );
        expect(withinRow(find.text(zhipuChat)), findsOneWidget);
        expect(
          withinRow(find.text('未配置有效的 API Key')),
          configured ? findsNothing : findsOneWidget,
        );
        expect(
          withinRow(find.byType(Switch)),
          configured ? findsOneWidget : findsNothing,
        );
      }

      checkRow('智谱', configured: false);
      expect(registry.getProviderById(zhipuPreset.id), isNull);
      expect(store.writes, 0);
      await registry.saveCustom(
        zhipuPreset.copyWith(
          title: '我的智谱',
          logoAsset: null,
          model: 'glm-4-flash',
          apiKeys: alice.apiKeys,
        ),
      );
      registry.refresh();
      await tester.pumpAndSettle();
      checkRow('我的智谱', configured: true);
      expect(find.text('智谱'), findsNothing);
      expect(find.text(zhipuChat), findsOneWidget);
      await tester.tap(find.text('我的智谱'));
      await tester.pumpAndSettle();
      expect(find.text('glm-4-flash'), findsOneWidget);
      expect(find.text('已保存在本机，留空沿用原密钥'), findsOneWidget);
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      checkRow('我的智谱', configured: true);
      expect(store.writes, 1);

      await registry.deleteProvider(zhipuPreset.id);
      await tester.pumpAndSettle();
      checkRow('智谱', configured: false);
      expect(store.data, isNull);
    },
  );

  test(
    'custom full URLs are opaque even when they use the official domain',
    () {
      for (final base in [
        zhipuBase,
        'https://open.bigmodel.cn/api/coding/paas/v4',
      ]) {
        for (final exact in [true, false]) {
          for (final tail in [
            '',
            '/',
            '/chat/completions',
            '/chat/completions/',
          ]) {
            final ep = AiEndpoint.parse(
              '$base$tail',
              AiProtocol.openai,
              exact: exact,
            );
            expect(
              ep.request.toString(),
              exact ? '$base$tail' : '$base/chat/completions',
            );
            if (!exact || tail.startsWith('/chat/')) {
              expect(ep.models.toString(), '$base/models');
              expect(ep.sdkBase, base);
            }
          }
        }
      }
      for (final other in [
        'https://open.bigmodel.cn.proxy.invalid/api/paas/v4',
        'https://open.bigmodel.cn:444/api/paas/v4',
        'https://open.bigmodel.cn/private/v4?version=2',
        'https://proxy.invalid/v1',
      ]) {
        expect(
          AiEndpoint.parse(
            other,
            AiProtocol.openai,
            exact: true,
          ).request.toString(),
          other,
        );
      }
    },
  );

  test('SDK sends a saved exact address unchanged, without domain-based corrections', () async {
    final profile = _profile(
      AiProtocol.openai,
      zhipuBase,
    ).copyWith(model: 'glm-4-flash');
    final calls = <http.Request>[];
    await http.runWithClient(
      () async {
        await fetchAiModels(
          url: profile.url,
          apiKey: profile.currentApiKey!,
          exact: true,
        );
        expect(
          await aiGenerateStream([
            ChatMessage.humanText('test'),
          ], grant: ReadingGrant.input, recipient: profile).last,
          'ack',
        );
      },
      () => MockClient((req) async {
        calls.add(req);
        if (req.method == 'GET') return http.Response('{"data":[]}', 200);
        return answer('ack');
      }),
    );
    expect(calls.map((r) => r.url.toString()), [
      'https://open.bigmodel.cn/api/paas/models',
      zhipuBase,
    ]);
    expect(jsonDecode(calls.last.body)['model'], 'glm-4-flash');
    expect(calls.last.headers['authorization'], 'Bearer openai-secret');
    expect(calls.last.followRedirects, isFalse);
  });

  testWidgets(
    'explicit Zhipu preset on a phone sends only the selected model and saves a separate account',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(384, 790));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final calls = <http.Request>[];
      Future<void> tap(String text) async {
        await tester.ensureVisible(find.text(text));
        await tester.tap(find.text(text));
        if (text == '测试连接') {
          // Allow the SDK and the mock HTTP stream to finish outside fake time
          // before settling the loading animation.
          for (var i = 0; i < 4; i++) {
            await tester.pump();
            await tester.runAsync(() => Future<void>.delayed(Duration.zero));
          }
        }
        await tester.pumpAndSettle();
      }

      Future<void> fill(String label, String value) async {
        final field = find.byWidgetPredicate(
          (w) => w is TextField && w.decoration?.labelText == label,
        );
        await tester.enterText(field, value);
        await tester.pumpAndSettle();
      }

      await http.runWithClient(
        () async {
          await tester.pumpWidget(
            const ProviderScope(
              child: MaterialApp(
                locale: Locale('zh'),
                localizationsDelegates: L10n.localizationsDelegates,
                supportedLocales: L10n.supportedLocales,
                home: AiProviderListPage(),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(ModelGateway.resolve(id: zhipuPreset.id), isNull);
          await tap('智谱');
          expect(find.text(zhipuChat), findsOneWidget);
          expect(find.text('使用完整请求地址'), findsNothing);
          expect(find.text('glm-4.7-flash'), findsOneWidget);
          expect(find.text('生图模型'), findsNothing);
          expect(calls, isEmpty);
          await fill('API Key', 'fixture-key');
          await fill('模型', 'glm-4-flash');
          await tap('测试连接');
          expect(calls.single.url.toString(), zhipuChat);
          expect(jsonDecode(calls.single.body)['model'], 'glm-4-flash');
          expect(calls.single.headers['authorization'], 'Bearer fixture-key');
          expect(store.writes, 0);
          expect(ModelGateway.resolve(), alice);
          expect(find.text('连接成功'), findsOneWidget);
          expect(find.textContaining('Bad state'), findsNothing);
          await tap('确认');
          await tap('测试连接');
          expect(calls.length, 2);
          expect(calls.last.url.toString(), zhipuChat);
          expect(find.textContaining('未找到该模型'), findsOneWidget);
          expect(find.textContaining('HTTP 400 · 1211'), findsOneWidget);
          expect(find.textContaining('预算'), findsNothing);
          expect(find.textContaining('private-text'), findsNothing);
          expect(find.textContaining('Bad state'), findsNothing);
          expect(find.text('连接成功'), findsNothing);
          await tap('确认');
          await tap('保存');
          final saved = ModelGateway.resolve(id: zhipuPreset.id)!;
          expect(saved.url, zhipuChat);
          expect(saved.model, 'glm-4-flash');
          expect(saved.currentApiKey, 'fixture-key');
          expect(ModelGateway.resolve(), alice);
          expect(find.text('智谱'), findsOneWidget);
          expect(
            Prefs().prefs.getString('aiProviders'),
            isNot(contains('fixture-key')),
          );
          await tap('智谱');
          expect(find.text('使用完整请求地址'), findsNothing);
          expect(find.text('已保存在本机，留空沿用原密钥'), findsOneWidget);
          await tap('获取模型列表');
          expect(calls.last.method, 'GET');
          expect(calls.last.url.toString(), '$zhipuBase/models');
          await tester.tap(
            find.descendant(
              of: find.widgetWithText(ListTile, 'new-painter'),
              matching: find.byTooltip('设为默认生图模型'),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.text('默认生图模型 · new-painter'), findsOneWidget);
          expect(Prefs().defaultImageModel, isNull);
          await tap('保存');
          expect(Prefs().defaultImageModel, (
            providerId: zhipuPreset.id,
            model: 'new-painter',
          ));
          expect(
            ModelGateway.resolve(id: zhipuPreset.id)!.model,
            'glm-4-flash',
          );
          expect(ModelGateway.resolve(), alice);
          expect(store.writes, 1);
          expect(calls, hasLength(3));
        },
        () => MockClient((req) async {
          calls.add(req);
          if (req.method == 'GET') {
            return http.Response(
              '{"data":[{"id":"new-painter"},{"id":"another-model"}]}',
              200,
            );
          }
          if (calls.length == 2) {
            return http.Response(
              '{"error":{"code":"1211","message":"private-text"}}',
              400,
            );
          }
          return req.url.toString() == zhipuChat
              ? answer('ack')
              : http.Response('not found', 404);
        }),
      );
    },
  );

  for (final (status, code, problem) in [
    (400, '1211', AiProblem.model),
    (400, 1214, AiProblem.parameters),
    (400, '1222', AiProblem.address),
    (401, '1003', AiProblem.authentication),
    (403, '1220', AiProblem.access),
    (429, '1113', AiProblem.credit),
    (429, '1302', AiProblem.rate),
    (429, '1311', AiProblem.access),
    (404, 'model_not_found', AiProblem.model),
    (404, 'unknown-private', AiProblem.address),
    (307, 'unknown-private', AiProblem.address),
    (503, 'unknown-private', AiProblem.server),
  ]) {
    test(
      'SDK classifies $status / $code without leaking response data or retrying',
      () async {
        var calls = 0;
        final provider = zhipuPreset.copyWith(apiKeys: alice.apiKeys);
        await http.runWithClient(
          () async {
            await expectLater(
              aiGenerateStream([
                ChatMessage.humanText('question'),
              ], grant: ReadingGrant.input, recipient: provider).last,
              throwsA(
                isA<AiRequestFailure>()
                    .having((e) => e.problem, 'type', problem)
                    .having((e) => e.status, 'HTTP', status)
                    .having(
                      (e) => e.toString(),
                      'details',
                      isNot(contains('private')),
                    ),
              ),
            );
          },
          () => MockClient((req) async {
            calls++;
            return http.Response(
              jsonEncode({
                'error': {
                  'code': code,
                  'message': 'private question and private key',
                },
              }),
              status,
              headers: {'location': 'https://other.invalid/secret'},
            );
          }),
        );
        expect(calls, 1);
      },
    );
  }

  testWidgets(
    'opening and saving an existing custom profile does not convert it to Zhipu',
    (tester) async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final profile = _profile(
        AiProtocol.openai,
        zhipuBase,
      ).copyWith(model: 'glm-4-flash');
      await container.read(aiProvidersProvider.notifier).saveCustom(profile);
      final stored = ModelGateway.resolve(id: profile.id)!;
      expect(stored.url, zhipuBase);
      expect(stored.model, profile.model);
      expect(stored.currentApiKey, profile.currentApiKey);
      expect(
        ModelGateway.config(stored).baseUrl,
        'https://open.bigmodel.cn/api/paas',
      );
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            locale: const Locale('zh'),
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: AiProviderDetailPage(providerId: profile.id),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(zhipuChat), findsNothing);
      expect(find.text(zhipuBase), findsWidgets);
      expect(find.text('使用完整请求地址'), findsOneWidget);
      expect(find.text('已保存在本机，留空沿用原密钥'), findsOneWidget);
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      final edited = ModelGateway.resolve(id: profile.id)!;
      expect(edited.url, zhipuBase);
      expect(edited.id, profile.id);
      expect(store.writes, 1);
      expect(ModelGateway.resolve(id: zhipuPreset.id), isNull);
      expect(edited.model, profile.model);
      expect(edited.currentApiKey, profile.currentApiKey);
      expect(
        Prefs().prefs.getString('aiProviders'),
        isNot(contains('openai-secret')),
      );
    },
  );

  test('a missing model list does not invalidate chat credentials', () async {
    var calls = 0;
    final p = _profile(AiProtocol.openai, zhipuChat);
    await http.runWithClient(
      () async {
        await expectLater(
          fetchAiModels(url: p.url, apiKey: p.currentApiKey!, exact: true),
          throwsA(
            isA<AiRequestFailure>().having(
              (e) => e.problem,
              'discovery',
              AiProblem.discovery,
            ),
          ),
        );
        expect(calls, 1);
        expect(
          await aiGenerateStream([
            ChatMessage.humanText('test'),
          ], grant: ReadingGrant.input, recipient: p).last,
          'ok',
        );
      },
      () => MockClient((req) async {
        calls++;
        if (req.method == 'GET') {
          return http.Response('<html>private-text</html>', 404);
        }
        return answer('ok');
      }),
    );
    expect(calls, 2);
  });

  test(
    'unknown provider does not inherit Zhipu-specific error meanings',
    () async {
      final response = http.StreamedResponse(
        Stream.value(
          utf8.encode('{"error":{"code":"1113","message":"private"}}'),
        ),
        429,
      );
      final failure = await AiRequestFailure.fromResponse(
        response,
        providerId: _profile(AiProtocol.openai, zhipuChat).id,
      );
      expect(failure.problem, AiProblem.rate);
      expect(failure.code, isNull);
      expect(failure.toString(), 'HTTP 429');
    },
  );

  test('empty SSE reply is not a success or a local budget failure', () async {
    await http.runWithClient(
      () async {
        await expectLater(
          aiGenerateStream([
            ChatMessage.humanText('test'),
          ], grant: ReadingGrant.input, recipient: _profile(AiProtocol.openai, zhipuChat)).last,
          throwsA(
            isA<AiRequestFailure>().having(
              (e) => e.problem,
              'empty reply',
              AiProblem.reply,
            ),
          ),
        );
      },
      () => MockClient(
        (_) async => http.Response(
          'data: [DONE]\n\n',
          200,
          headers: {'content-type': 'text/event-stream'},
        ),
      ),
    );
  });

  test('accept root, prefixed base and standard request URL exactly once', () {
    for (final protocol in [AiProtocol.openai, AiProtocol.claude]) {
      final path = protocol == AiProtocol.claude
          ? 'messages'
          : 'chat/completions';
      for (final suffix in [
        '',
        '/',
        '/v1',
        '/v1/',
        '/v1/$path',
        '/v1/$path/',
      ]) {
        final endpoint = AiEndpoint.parse(
          'https://chat.invalid$suffix',
          protocol,
        );
        expect(endpoint.request.path, '/v1/$path');
        expect(endpoint.models.path, '/v1/models');
        expect(
          endpoint.sdkBase,
          protocol == AiProtocol.claude
              ? 'https://chat.invalid'
              : 'https://chat.invalid/v1',
        );
      }
      final proxy = AiEndpoint.parse(
        'http://localhost:8000/openai/v1/',
        protocol,
      );
      expect(proxy.request.path, '/openai/v1/$path');
      expect(proxy.models.path, '/openai/v1/models');
    }
    for (final address in [
      'not-a-url',
      'ftp://x.invalid',
      'https://key@x.invalid',
      'https://x.invalid#foo',
      'https://x.invalid/?api_key=secret',
      'https://x.invalid/v1/responses',
      'https://x.invalid/v1/messages',
    ]) {
      expect(
        () => AiEndpoint.parse(address, AiProtocol.openai),
        throwsFormatException,
      );
    }
  });

  for (final protocol in [AiProtocol.openai, AiProtocol.claude]) {
    final claude = protocol == AiProtocol.claude;
    for (final exact in [false, true]) {
      test(
        '$protocol list and streaming use same endpoint, key and model (exact $exact)',
        () async {
          final endpoint = AiEndpoint.parse(
            exact
                ? 'https://custom.invalid/proxy/run?api-version=2025-10'
                : 'https://custom.invalid/proxy/v1',
            protocol,
            exact: exact,
          );
          final p = _profile(protocol, endpoint.request.toString());
          final calls = <http.Request>[];
          await http.runWithClient(
            () async {
              expect(
                await fetchAiModels(
                  url: p.url,
                  apiKey: p.currentApiKey!,
                  protocol: p.protocol,
                  exact: true,
                ),
                ['m1', 'm2'],
              );
              expect(
                await aiGenerateStream([
                  ChatMessage.humanText('hello'),
                ], grant: ReadingGrant.input, recipient: p).last,
                'ack',
              );
            },
            () => MockClient((req) async {
              calls.add(req);
              if (req.method == 'GET') {
                return http.Response(
                  '{"data":[{"id":"m2"},{"id":"m1"},{"id":"m2"}]}',
                  200,
                );
              }
              return claude ? _claude() : answer('ack');
            }),
          );
          expect(calls.map((r) => r.url), [endpoint.models, endpoint.request]);
          expect(calls.map((r) => r.method), ['GET', 'POST']);
          final body = jsonDecode(calls.last.body);
          expect(body['model'], p.model);
          expect(body['stream'], isTrue);
          expect(body['reasoning_effort'], isNull);
          expect(body['thinking'], isNull);
          expect(body['output_config'], isNull);
          expect(body['messages'].toString(), contains('hello'));
          for (final call in calls) {
            expect(call.followRedirects, isFalse);
            expect(call.body, isNot(contains('secret')));
            if (claude) {
              expect(call.headers['x-api-key'], p.currentApiKey);
              expect(call.headers['anthropic-version'], '2023-06-01');
              expect(call.headers['authorization'], isNull);
            } else {
              expect(
                call.headers['authorization'],
                'Bearer ${p.currentApiKey}',
              );
              expect(call.headers['x-api-key'], isNull);
            }
          }
        },
      );
    }
  }

  test(
    'discovery refuses redirects and never displays provider response bodies',
    () async {
      final calls = <http.Request>[];
      await http.runWithClient(
        () async {
          await expectLater(
            fetchAiModels(url: 'https://test.invalid', apiKey: 'private'),
            throwsA(
              predicate(
                (e) =>
                    e.toString().contains('302') &&
                    !e.toString().contains('private'),
              ),
            ),
          );
        },
        () => MockClient((r) async {
          calls.add(r);
          return http.Response(
            'private',
            302,
            headers: {'location': 'https://elsewhere.invalid'},
          );
        }),
      );
      expect(calls.single.followRedirects, isFalse);
    },
  );

  test('device-only credentials survive restart and failures without crossing recipients', () async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final notifier = container.read(aiProvidersProvider.notifier);
    final a = _profile(
      AiProtocol.openai,
      'https://alpha.invalid/v1/chat/completions',
    );
    final b = _profile(AiProtocol.claude, 'https://beta.invalid/v1/messages');
    await notifier.saveCustom(a);
    await notifier.saveCustom(b);
    expect(ModelGateway.resolve(), alice);
    notifier.setSelectedProvider(a.id);
    notifier.toggleProvider(b.id, false);
    notifier.toggleProvider(b.id, true);
    expect(Prefs().prefs.getString('aiProviders'), isNot(contains('-secret')));
    CustomAiKeys.device = CustomAiKeys(store);
    expect(ModelGateway.resolve()?.canSend, isFalse);
    await CustomAiKeys.device.restoreIfNeeded(Prefs().getAiProviders());
    notifier.refresh();
    expect(notifier.getSelectedProvider()?.currentApiKey, a.currentApiKey);
    expect(ModelGateway.resolve(id: b.id)?.currentApiKey, b.currentApiKey);
    expect(
      CustomAiKeys.device.attach(a.copyWith(url: b.url)).currentApiKey,
      isNull,
    );
    expect(
      CustomAiKeys.device
          .attach(a.copyWith(protocol: b.protocol))
          .currentApiKey,
      isNull,
    );
    store.writeFails = true;
    await expectLater(
      notifier.saveCustom(a.copyWith(url: b.url)),
      throwsStateError,
    );
    expect(ModelGateway.resolve()?.url, a.url);
    await expectLater(notifier.deleteProvider(a.id), throwsStateError);
    expect(ModelGateway.resolve()?.currentApiKey, a.currentApiKey);
    store.writeFails = false;
    await notifier.deleteProvider(a.id);
    expect(ModelGateway.resolve(), isNull);
    expect(ModelGateway.resolve(id: b.id)?.currentApiKey, b.currentApiKey);
    expect(store.data, isNot(contains('openai-secret')));
    await notifier.deleteProvider(b.id);
    expect(store.data, isNull);
  });

  for (final protocol in [AiProtocol.openai, AiProtocol.claude]) {
    final claude = protocol == AiProtocol.claude;
    final title = claude ? '自定义 Claude' : '自定义 OpenAI';
    testWidgets(
      '$title config, manual model, discovery, unsaved test, save and edit',
      (tester) async {
        final requests = <http.Request>[];
        final name = 'my-${protocol.name}';
        final primary = 'https://${protocol.name}.invalid/gateway/v1';
        final endpoint = '$primary/${claude ? 'messages' : 'chat/completions'}';
        tester.view.physicalSize = const Size(860, 1050);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        Finder field(String label) => find.byWidgetPredicate(
          (widget) =>
              widget is TextField && widget.decoration?.labelText == label,
        );
        Future<void> tap(String label) async {
          final item = find.text(label);
          await tester.ensureVisible(item);
          await tester.tap(item);
          await tester.pumpAndSettle();
        }

        await http.runWithClient(
          () async {
            await tester.pumpWidget(
              ProviderScope(
                child: MaterialApp(
                  locale: const Locale('zh'),
                  localizationsDelegates: L10n.localizationsDelegates,
                  supportedLocales: L10n.supportedLocales,
                  home: const AiProviderListPage(),
                ),
              ),
            );
            await tester.pumpAndSettle();
            expect(find.text('自定义 OpenAI'), findsOneWidget);
            expect(find.text('自定义 Claude'), findsOneWidget);
            await tap(title);
            expect(
              tester.widget<TextField>(field('API Key')).obscureText,
              isTrue,
            );
            await tester.enterText(field('供应商名称'), name);
            await tester.enterText(field('API 地址'), primary);
            await tester.enterText(field('API Key'), 'unique-secret');
            await tester.enterText(field('模型'), 'manual');
            await tester.pumpAndSettle();
            expect(find.text(endpoint), findsOneWidget);
            expect(requests, isEmpty);
            await tap('获取模型列表');
            expect(requests.single.url.toString(), '$primary/models');
            await tap('listed');
            expect(
              tester.widget<TextField>(field('模型')).controller!.text,
              'listed',
            );
            await tester.tap(
              find.byKey(const ValueKey('model-effort-settings')),
            );
            await tester.pumpAndSettle();
            final high = find.byKey(const ValueKey('effort-high'));
            await tester.ensureVisible(high);
            await tester.tap(high);
            await tester.pumpAndSettle();
            await tap('测试连接');
            final body = jsonDecode(requests.last.body);
            if (claude) {
              expect(body['output_config']['effort'], 'high');
              expect(body['thinking'], {'type': 'adaptive'});
              expect(body['reasoning_effort'], isNull);
            } else {
              expect(body['reasoning_effort'], 'high');
              expect(body['thinking'], isNull);
            }
            expect(requests.last.url.toString(), endpoint);
            expect(jsonDecode(requests.last.body)['model'], 'listed');
            expect(
              requests.last.headers[claude ? 'x-api-key' : 'authorization'],
              claude ? 'unique-secret' : 'Bearer unique-secret',
            );
            expect(ModelGateway.resolve(), alice);
            expect(store.writes, 0);
            await tap('确认');
            await tester.enterText(field('模型'), 'manual');
            await tap('设为默认');
            await tap('保存');
            final saved = ModelGateway.resolve()!;
            expect(saved.title, name);
            expect(saved.model, 'manual');
            expect(saved.effort, AiReasoningEffort.auto);
            expect(saved.chooseModel('listed').effort, AiReasoningEffort.high);
            expect(saved.protocol, protocol);
            expect(saved.currentApiKey, 'unique-secret');
            expect(saved.url, endpoint);
            expect(
              Prefs().prefs.getString('aiProviders'),
              isNot(contains('unique-secret')),
            );
            await tap(name);
            expect(
              tester.widget<TextField>(field('API Key')).controller!.text,
              isEmpty,
            );
            await tester.enterText(field('模型'), 'new-model');
            await tap('保存');
            expect(ModelGateway.resolve()?.model, 'new-model');
            expect(ModelGateway.resolve()?.currentApiKey, 'unique-secret');
            expect(store.writes, 1);
            await tap(name);
            await tap('使用完整请求地址');
            await tester.enterText(
              field('API 地址'),
              'https://other.invalid/custom',
            );
            await tap('获取模型列表');
            await tap('保存');
            expect(requests, hasLength(2));
            expect(ModelGateway.resolve()?.url, endpoint);
            await tester.enterText(field('API Key'), 'changed-secret');
            await tap('保存');
            expect(ModelGateway.resolve()?.url, 'https://other.invalid/custom');
            expect(ModelGateway.resolve()?.currentApiKey, 'changed-secret');
            expect(store.data, isNot(contains('unique-secret')));
          },
          () => MockClient((req) async {
            requests.add(req);
            if (req.method == 'GET') {
              return http.Response('{"data":[{"id":"listed"}]}', 200);
            }
            return claude ? _claude() : answer('ack');
          }),
        );
      },
    );
  }
}
