import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/service/ai/privacy.dart';
import 'package:anx_reader/models/ai_provider.dart';
import 'package:anx_reader/service/voice/assistant.dart';
import 'package:anx_reader/service/voice/config.dart';
import 'package:anx_reader/service/voice/speech.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'vault_session_test.dart' show TestStore;

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await Prefs().initPrefs();
  });

  test(
    'voice keys are isolated by provider and never stored in preferences',
    () async {
      final store = TestStore();
      const config = VoiceConfig(
        keys: {
          SpeechProvider.deepseek: 'deepseek-secret',
          SpeechProvider.doubao: 'doubao-secret',
        },
      );
      await config.save(store);
      final restored = await VoiceConfig.load(store);
      expect(restored.keys, config.keys);
      expect(restored.directChat, isTrue);
      expect(AssistantChat.select(restored, null)?.label, contains('DeepSeek'));
      expect(AssistantChat.select(const VoiceConfig(), null), isNull);
      expect(
        jsonEncode(await Prefs().buildPrefsBackupMap()),
        isNot(contains('secret')),
      );
      expect(VoiceConfig.validKey('key\r\nBad: header'), false);
      await const VoiceConfig().save(store);
      expect(store.data, isNull);
    },
  );

  test('only an explicit Doubao realtime choice enables live audio', () async {
    final store = TestStore();
    for (final oldValue in [false, true]) {
      await store.write(
        jsonEncode({
          'provider': 'doubao',
          'doubaoFiles': oldValue,
          'doubao': 'mock',
        }),
      );
      final config = await VoiceConfig.load(store);
      expect(config.realtime, isFalse);
      expect(config.doubaoFileMode, DoubaoFileMode.standard);
      final engine = SpeechEngine.create(config);
      addTearDown(engine.close);
      expect(engine, isA<DoubaoRecordedSpeech>());
    }
    for (final provider in SpeechProvider.values) {
      await VoiceConfig(
        keys: {provider: 'mock'},
        provider: provider,
        doubaoMode: SpeechMode.realtime,
      ).save(store);
      final saved = await VoiceConfig.load(store);
      expect(saved.realtime, provider == SpeechProvider.doubao);
      final engine = SpeechEngine.create(saved);
      addTearDown(engine.close);
      expect(
        engine,
        saved.realtime ? isA<DoubaoSpeech>() : isA<DeepSeekSpeech>(),
      );
    }
  });

  test(
    'DeepSeek sends only one multipart WAV with the exact PCM and Bearer key',
    () async {
      int calls = 0;
      final pcm = Uint8List.fromList(
        List.generate(32000, (index) => index % 255),
      );
      final engine = DeepSeekSpeech(
        'test-token',
        client: MockClient((request) async {
          calls++;
          expect(
            request.url.toString(),
            'https://api.deepseek.com/v1/tools/asr',
          );
          expect(request.headers['Authorization'], 'Bearer test-token');
          expect(
            request.headers['content-type'],
            startsWith('multipart/form-data'),
          );
          expect(request.followRedirects, false);
          final wire = latin1.decode(request.bodyBytes);
          expect(wire, contains('name="file"; filename="speech.wav"'));
          expect(wire, isNot(contains('test-token')));
          final wav = ByteData.sublistView(
            request.bodyBytes,
            wire.indexOf('RIFF'),
          );
          expect(wav.getUint32(4, Endian.little), pcm.length + 36);
          expect(wav.getUint16(20, Endian.little), 1);
          expect(wav.getUint16(22, Endian.little), 1);
          expect(wav.getUint32(24, Endian.little), 16000);
          expect(wav.getUint16(34, Endian.little), 16);
          expect(wav.getUint32(40, Endian.little), pcm.length);
          expect(
            wav.buffer.asUint8List(wav.offsetInBytes + 44, pcm.length),
            pcm,
          );
          return http.Response.bytes(utf8.encode('{"text":" 把字号调大一点。 "}'), 200);
        }),
      );
      addTearDown(engine.close);
      await engine.open((_) {}, (_) {});
      engine.add(pcm.sublist(0, 24));
      engine.add(pcm.sublist(24));
      expect(calls, 0);
      expect(await engine.finish(), '把字号调大一点。');
      expect(calls, 1);
    },
  );

  test(
    'DeepSeek rejects empty, oversized audio and auth failures without retries',
    () async {
      int calls = 0;
      final engine = DeepSeekSpeech(
        'secret',
        client: MockClient((_) async {
          calls++;
          return http.Response('{"text":"secret"}', 401);
        }),
      );
      addTearDown(engine.close);
      await expectLater(engine.finish(), throwsA(SpeechError.empty));
      engine.add(Uint8List(maxPcmBytes));
      expect(() => engine.add(Uint8List(2)), throwsA(isA<SpeechError>()));
      await expectLater(engine.finish(), throwsA(SpeechError.auth));
      expect(calls, 1);
    },
  );

  Future<DoubaoSpeech> fixture(void Function(WebSocket, Map) onData) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      expect(request.headers.value('X-Api-Key'), 'doubao-test');
      final ws = await WebSocketTransformer.upgrade(request);
      ws.listen((data) => onData(ws, jsonDecode(data as String) as Map));
    });
    final engine = DoubaoSpeech(
      'doubao-test',
      connect: (url, headers, client) {
        expect(
          url,
          'wss://openspeech.bytedance.com/api/v3/speech-to-text/realtime',
        );
        return WebSocket.connect(
          'ws://127.0.0.1:${server.port}',
          headers: headers,
          customClient: client,
        );
      },
    );
    addTearDown(engine.close);
    return engine;
  }

  test('Doubao streams 50ms frames, replaces partials, waits for final tail', () async {
    final ids = <String>{};
    final frames = <Uint8List>[];
    final previews = <String>[];
    final engine = await fixture((ws, event) {
      expect(ids.add(event['event_id'] as String), true);
      switch (event['type']) {
        case 'session.create':
          final input = event['session']['audio']['input'];
          expect(input['format'], {'type': 'pcm', 'rate': 16000});
          expect(input['transcription']['model'], 'seed-asr-realtime-2.0');
          expect(input['transcription']['delay'], 'medium');
          ws.add('{"type":"session.created"}');
        case 'input_audio_buffer.append':
          frames.add(base64Decode(event['audio'] as String));
          if (frames.length == 1) {
            ws.add(
              '{"type":"input_audio_buffer.speech_started","item_id":"1"}',
            );
            for (final text in ['中', '中国']) {
              ws.add(
                '{"type":"conversation.item.input_audio_transcription.partial","item_id":"1","partial_transcript":"$text"}',
              );
            }
            ws.add(
              '{"type":"input_audio_buffer.speech_started","item_id":"2"}',
            );
          }
        case 'session.close':
          ws.add(
            '{"type":"conversation.item.input_audio_transcription.completed","item_id":"2","transcript":"英文。"}',
          );
          ws.add(
            '{"type":"conversation.item.input_audio_transcription.completed","item_id":"1","transcript":"中文。"}',
          );
          ws.add('{"type":"session.closed"}');
      }
    });
    await engine.open(previews.add, (e) => fail(e.message));
    engine.add(Uint8List(1000));
    engine.add(Uint8List(2480));
    expect(await engine.finish(), '中文。英文。');
    expect(frames.map((p) => p.length), [1600, 1600, 280]);
    expect(previews, containsAllInOrder(['中', '中国', '中文。英文。']));
  });

  test('Doubao fails closed if service drops after a partial', () async {
    final engine = await fixture((ws, event) {
      if (event['type'] == 'session.create') {
        ws.add('{"type":"session.created"}');
      } else if (event['type'] == 'session.close') {
        ws.add(
          '{"type":"conversation.item.input_audio_transcription.partial","item_id":"1","partial_transcript":"删除"}',
        );
        ws.close();
      }
    });
    await engine.open((_) {}, (_) {});
    engine.add(Uint8List(1600));
    await expectLater(engine.finish(), throwsA(SpeechError.network));
  });

  test(
    'Doubao reports authorization error before microphone capture',
    () async {
      final engine = await fixture((ws, event) {
        ws.add('{"type":"error","error":{"code":"authorization_error"}}');
      });
      await expectLater(engine.open((_) {}, (_) {}), throwsA(SpeechError.auth));
    },
  );

  test(
    'chat sends a chosen excerpt and scoped follow-up, no tools or ASR key',
    () async {
      final requests = <Map>[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        expect(request.uri.path, '/v1/chat/completions');
        expect(request.headers.value('authorization'), 'Bearer chat-test');
        final body = await utf8.decoder.bind(request).join();
        expect(body, isNot(contains('speech-secret')));
        final payload = jsonDecode(body) as Map;
        expect(payload['tools'], isNull);
        requests.add(payload);
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode({
            'id': '1',
            'object': 'chat.completion',
            'created': 1,
            'model': 'test',
            'choices': [
              {
                'index': 0,
                'finish_reason': 'stop',
                'message': {'role': 'assistant', 'content': '翻译结果'},
              },
            ],
            'usage': {
              'prompt_tokens': 8,
              'completion_tokens': 2,
              'total_tokens': 10,
            },
          }),
        );
        await request.response.close();
      });
      final provider = AiProvider(
        id: 'test',
        title: 'local',
        model: 'test',
        protocol: AiProtocol.openai,
        url: 'http://127.0.0.1:${server.port}/v1/chat/completions',
        apiKeys: const [AiApiKey(id: 'key', key: 'chat-test')],
      );
      final chat = AssistantChat.select(
        const VoiceConfig(
          provider: SpeechProvider.doubao,
          keys: {SpeechProvider.doubao: 'speech-secret'},
        ),
        provider,
      )!;
      addTearDown(chat.close);
      await expectLater(
        chat.ask('翻译', '私有选文'),
        throwsA(isA<AiPrivacyDenied>()),
      );
      expect(requests, isEmpty);
      await Prefs().saveAiPrivacy({AiData.bookText});
      expect(await chat.ask('翻译', '私有选文'), '翻译结果');
      await Prefs().saveAiPrivacy({});
      expect(await chat.ask('再解释一下', null), '翻译结果');

      expect(await chat.ask('早安', null), '翻译结果');
      expect(jsonEncode(requests[0]), contains('私有选文'));
      expect(jsonEncode(requests[1]), isNot(contains('私有选文')));
      expect(jsonEncode(requests[2]), isNot(contains('私有选文')));
    },
  );

  test('settings proposals are limited, pending until confirmation and reject stale state', () async {
    final change = SettingChange.parse('{"setting":"fontSize","value":"up"}')!;
    expect(Prefs().bookStyle.fontSize, 1.4);
    expect(change.description, contains('1.4 → 1.5'));
    await change.apply();
    expect(Prefs().bookStyle.fontSize, 1.5);
    expect(await change.apply(), contains('重新提问'));
    for (final value in [
      '{"setting":"trustUserCertificates","value":true}',
      '{"setting":"theme","value":"red"}',
      '{"setting":"fontSize","value":10}',
      '{"setting":"fontSize","value":-2}',
      '{"setting":"theme","value":"dark","extra":true}',
      '{"setting":"lineHeight","value":"1.8"}',
      '把字号调大一点',
    ]) {
      expect(SettingChange.parse(value), isNull);
    }
    expect(Prefs().themeMode, ThemeMode.system);
    final theme = SettingChange.parse('{"setting":"theme","value":"dark"}')!;
    await theme.apply();
    expect(Prefs().themeMode, ThemeMode.dark);
    expect(Prefs().trustUserCertificates, false);
  });
}
