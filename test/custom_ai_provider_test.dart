import 'dart:convert';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/models/ai_provider.dart';
import 'package:anx_reader/page/settings_page/ai_provider_list_page.dart';
import 'package:anx_reader/providers/ai_providers.dart';
import 'package:anx_reader/service/ai/ai_endpoint.dart';
import 'package:anx_reader/service/ai/ai_model_service.dart';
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
                ], recipient: p).last,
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
            await tap('测试连接');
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
