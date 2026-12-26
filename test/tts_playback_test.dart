import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/page/settings_page/narrate.dart';
import 'package:anx_reader/service/ai/privacy.dart';
import 'package:anx_reader/service/tts/base_tts.dart';
import 'package:anx_reader/service/tts/cloud_tts.dart';
import 'package:anx_reader/service/tts/online_tts.dart';
import 'package:audioplayers/audioplayers.dart';
import 'package:anx_reader/service/tts/system_tts.dart';
import 'package:anx_reader/service/tts/tts_service.dart';
import 'package:anx_reader/service/vault/device_store.dart';
import 'package:anx_reader/service/voice/speech_transport.dart';
import 'package:anx_reader/widgets/common/reader_dropdown.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'ai_permissions.dart';

class _Store implements DeviceStore {
  String? value;
  @override
  Future<void> delete() async => value = null;
  @override
  Future<String?> read() async => value;
  @override
  Future<void> write(String input) async => value = input;
}

class _Audio extends Fake implements AudioPlayer {
  final events = StreamController<void>.broadcast();
  int count = 0;
  int pauses = 0;
  Completer<void>? resuming;
  @override
  Future<void> pause() async {
    pauses++;
  }

  @override
  Future<void> resume() async {
    await resuming?.future;
  }

  @override
  Future<void> setAudioContext(AudioContext ctx) async {
    expect(ctx.android.audioFocus, AndroidAudioFocus.none);
  }

  @override
  Stream<void> get onPlayerComplete => events.stream;
  @override
  Future<void> setReleaseMode(ReleaseMode mode) async {}
  @override
  Future<void> setVolume(double volume) async {}
  @override
  Future<void> play(
    Source source, {
    double? volume,
    double? balance,
    AudioContext? ctx,
    Duration? position,
    PlayerMode? mode,
  }) async {
    count++;
  }

  @override
  Future<void> dispose() async {
    await events.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'aiPrivacy': privacyFixture({AiExtra.narration}),
    });
    await Prefs().initPrefs();
  });

  testWidgets('narration settings expose seven engines and remember autoplay', (
    tester,
  ) async {
    const locale = Locale('zh', 'CN');
    final l = (await tester.runAsync(() => L10n.delegate.load(locale)))!;
    await tester.pumpWidget(
      const ProviderScope(
        child: MaterialApp(
          locale: locale,
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: Scaffold(body: NarrateSettings()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(Prefs().ttsAutoNextChapter, isTrue);
    await tester.tap(find.text(l.ttsAutoNextChapter));
    await tester.pumpAndSettle();
    await Prefs().initPrefs();
    expect(Prefs().ttsAutoNextChapter, isFalse);
    final field = find.byType(ReaderDropdown<String>);
    expect(
      tester.widget<ReaderDropdown<String>>(field).options.keys,
      TtsService.values.map((s) => s.name),
    );
    await tester.tap(field);
    await tester.pumpAndSettle();
    for (final name in ['豆包 2.0', 'MiniMax', 'ElevenLabs']) {
      expect(find.text(name), findsWidgets);
    }
    expect(TtsService.values, hasLength(7));
    const channel = MethodChannel('flutter_tts');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async => 1);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final option = find.text('MiniMax').last;
    await tester.ensureVisible(option);
    await tester.pumpAndSettle();
    await tester.tap(option);
    await tester.pumpAndSettle();
    expect(tester.widget<ReaderDropdown<String>>(field).value, 'minimax');
    await Prefs().initPrefs();
    expect(Prefs().ttsService, 'minimax');
    expect(Prefs().ttsAutoNextChapter, isFalse);
    expect(find.text(l.settingsNarrateGetVoiceList), findsOneWidget);
  });

  group('system speech completion', () {
    const channel = MethodChannel('flutter_tts');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final spoken = <String>[];
    final tts = SystemTts();
    late Completer<int> gate;
    late Completer<void> started;
    setUp(() {
      spoken.clear();
      started = Completer();
      gate = Completer();
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'speak') {
          spoken.add(
            Platform.isAndroid
                ? call.arguments['text']
                : call.arguments as String,
          );
          if (!started.isCompleted) started.complete();
          return gate.future;
        }
        return 1;
      });
    });
    tearDown(() async {
      await tts.stop();
      messenger.setMockMethodCallHandler(channel, null);
    });

    test(
      'waits for audio, includes every section opening, and ends once',
      () async {
        var cursor = 0;
        final sentences = ['开头', '对话', '下一小节', '对话', '最后一节', ''];
        await tts.init(
          () async => sentences.first,
          () async => sentences[++cursor],
          () async => '',
        );
        var ended = 0;
        tts.onPlaybackEnded = () => ended++;
        final play = tts.speak();
        await started.future;
        expect(cursor, 0);
        await tts.speak();
        gate.complete(1);
        await play;
        expect(spoken, sentences.take(5));
        expect(ended, 1);
        expect(tts.ttsStateNotifier.value, TtsStateEnum.stopped);
      },
      skip: Platform.isLinux,
    );
    test('late completion after stop cannot advance or restart', () async {
      int advances = 0;
      await tts.init(() async => 'start', () async {
        advances++;
        return '';
      }, () async => '');
      final play = tts.speak();
      await started.future;
      await tts.stop();
      gate.complete(1);
      await play;
      expect(advances, 0);
      expect(tts.isPlaying, isFalse);
    }, skip: Platform.isLinux);
    test('pause and resume repeat only interrupted sentence', () async {
      var advances = 0;
      await tts.init(() async => 'start', () async {
        advances++;
        return '';
      }, () async => '');
      final play = tts.speak();
      await started.future;
      await tts.pause();
      gate.complete(1);
      await play;
      expect(advances, 0);
      await tts.resume();
      expect(spoken, ['start', 'start']);
      expect(advances, 1);
    }, skip: Platform.isLinux);
  });

  test('online playback drains a short section and refills only after audio completion', () async {
    final player = _Audio();
    final requests = <String>[];
    final provider = CloudTts(
      TtsService.doubao,
      store: _Store()..value = 'test',
      client: () => MockClient((request) async {
        requests.add(
          jsonDecode(utf8.decode(request.bodyBytes))['req_params']['text'],
        );
        return http.Response('{"code":0,"data":"AQ=="}', 200);
      }),
    );
    var cursor = 0;
    final sentences = ['one', 'two', 'three', 'three', ''];
    final tts = OnlineTts.withPlayer(
      () => player,
      () async => cursor == 0 ? 'two' : '',
      () => provider,
    );
    await tts.init(
      () async => sentences.first,
      () async => sentences[++cursor],
      () async => '',
    );
    final playback = tts.speak();
    for (var i = 0; i < 4; i++) {
      await Future<void>.delayed(Duration.zero);
      expect(player.count, i + 1);
      expect(cursor, i);
      expect(requests, sentences.take(i == 0 ? 2 : i + 1));
      player.events.add(null);
    }
    await playback;
    expect(tts.isPlaying, isFalse);
    expect(requests, sentences.take(4));
  });

  test('manual pause wins over an in-flight online resume', () async {
    final player = _Audio();
    final provider = CloudTts(
      TtsService.doubao,
      store: _Store()..value = 'test',
      client: () => MockClient(
        (_) async => http.Response('{"code":0,"data":"AQ=="}', 200),
      ),
    );
    final tts = OnlineTts.withPlayer(
      () => player,
      () async => '',
      () => provider,
    );
    var advances = 0;
    await tts.init(() async => 'one', () async {
      advances++;
      return '';
    }, () async => '');
    final playback = tts.speak();
    await Future<void>.delayed(Duration.zero);
    await tts.pause();
    player.resuming = Completer<void>();
    final resuming = tts.resume();
    await tts.pause();
    player.resuming!.complete();
    await resuming;
    player.events.add(null);
    await Future<void>.delayed(Duration.zero);
    expect(player.pauses, 2);
    expect(advances, 0);
    expect(tts.ttsStateNotifier.value, TtsStateEnum.paused);
    await tts.stop();
    await playback;
    expect(advances, 0);
  });

  for (final service in CloudTts.providers.keys) {
    test(
      '$service sends one request with isolated key and decodes audio',
      () async {
        final store = _Store();
        var requests = 0;
        late http.Request sent;
        final provider = CloudTts(
          service,
          store: store,
          client: () => MockClient((request) async {
            sent = request;
            requests++;
            if (service == TtsService.elevenlabs) {
              return http.Response.bytes(
                [1, 2, 3],
                200,
                headers: {'content-type': 'audio/mpeg'},
              );
            }
            if (service == TtsService.minimax) {
              return http.Response(
                '{"data":{"audio":"010203"},"base_resp":{"status_code":0}}',
                200,
              );
            }
            return http.Response(
              '{"code":0,"data":"AQ==","sentence":{"text":"}{"}}\n{"code":0,"data":"AgM="}{"code":20000000}',
              200,
            );
          }),
        );
        Future<List<int>> speak() => provider.speak('选中内容', null, .6, 1);
        await expectLater(speak(), throwsA(isA<SpeechError>()));
        expect(requests, 0);
        await provider.saveKey('temporary-test-value');
        expect(await speak(), [1, 2, 3]);
        await Prefs().saveAiPrivacy({});
        await expectLater(speak(), throwsA(isA<AiPrivacyDenied>()));
        expect(requests, 1);
        await Prefs().saveAiPrivacy({AiData.bookText});
        expect(sent.followRedirects, isFalse);
        expect(sent.url.scheme, 'https');
        final body = jsonDecode(utf8.decode(sent.bodyBytes));
        expect((body['req_params'] ?? body)['text'], '选中内容');
        expect(jsonEncode(body), isNot(contains(store.value!)));
        expect(
          jsonEncode(await Prefs().buildPrefsBackupMap()),
          isNot(contains(store.value!)),
        );
        if (service == TtsService.doubao) {
          expect(sent.headers['x-api-resource-id'], 'seed-tts-2.0');
          expect(sent.url.host, 'openspeech.bytedance.com');
          expect(sent.headers['x-api-key'], store.value);
        } else if (service == TtsService.minimax) {
          expect(sent.headers['authorization'], 'Bearer ${store.value}');
          expect(sent.url.host, 'api.minimax.cn');
        } else {
          expect(sent.headers['xi-api-key'], store.value);
          expect(sent.url.host, 'api.elevenlabs.io');
        }
        await provider.clearKey();
        await expectLater(speak(), throwsA(isA<SpeechError>()));
        expect(requests, 1);
      },
    );
  }
  test('a malformed final frame or denial discards partial audio', () async {
    for (final tail in ['{"code":1}', '{"code":0']) {
      final tts = CloudTts(
        TtsService.doubao,
        store: _Store()..value = 'test',
        client: () => MockClient(
          (_) async => http.Response('{"code":0,"data":"AQ=="}$tail', 200),
        ),
      );
      await expectLater(
        tts.speak('test', null, .6, 1),
        throwsA(isA<SpeechError>()),
      );
    }
  });
}
