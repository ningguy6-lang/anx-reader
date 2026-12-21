import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/service/ai/privacy.dart';
import 'package:anx_reader/enums/hint_key.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/page/settings_page/voice.dart';
import 'package:anx_reader/service/voice/config.dart';
import 'package:anx_reader/service/voice/shortcut.dart';
import 'package:anx_reader/service/voice/speech.dart';
import 'package:anx_reader/widgets/voice/assistant_dialog.dart';
import 'package:anx_reader/widgets/voice/recording.dart';
import 'package:anx_reader/widgets/voice/voice_overlay.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:record/record.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'vault_session_test.dart' show TestStore;

class _RejectedShortcutWrite extends Fake implements SharedPreferences {
  String? _cached;
  @override
  Object? get(String key) => _cached;
  @override
  Future<bool> setString(String key, String value) async {
    _cached = value;
    return false;
  }

  @override
  Future<void> reload() async => _cached = null;
}

class _Recorder extends Fake implements AudioRecorder {
  bool permission = true;
  bool disposed = false;
  int permissionChecks = 0;
  int starts = 0;
  final pcm = StreamController<Uint8List>();
  @override
  Future<bool> hasPermission({bool request = true}) async {
    permissionChecks++;
    return permission;
  }

  @override
  Future<Stream<Uint8List>> startStream(RecordConfig config) async {
    starts++;
    expect(config.encoder, AudioEncoder.pcm16bits);
    expect(config.sampleRate, 16000);
    expect(config.numChannels, 1);
    return pcm.stream;
  }

  @override
  Stream<RecordState> onStateChanged() => const Stream.empty();
  @override
  Future<String?> stop() async {
    await pcm.close();
    return null;
  }

  @override
  Future<void> dispose() async {
    disposed = true;
    unawaited(pcm.close());
  }
}

class _LiveSocket extends Fake implements WebSocket {
  final received = StreamController<dynamic>();
  final sent = <Map<String, dynamic>>[];
  int connections = 0;
  Iterable<String> get types => sent.map((e) => e['type'] as String);

  Future<WebSocket> connect(
    String url,
    Map<String, String> headers,
    HttpClient client,
  ) async {
    connections++;
    return this;
  }

  void emit(String type, [Map<String, String> data = const {}]) =>
      received.add(jsonEncode({'type': type, ...data}));

  @override
  StreamSubscription<dynamic> listen(
    void Function(dynamic)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => received.stream.listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );

  @override
  void add(dynamic data) {
    sent.add(jsonDecode(data as String) as Map<String, dynamic>);
  }

  @override
  Future<void> close([int? code, String? reason]) => received.close();
}

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await Prefs().initPrefs();
  });

  test('dictation preserves surrounding draft, replaces selection and moves cursor', () {
    final c = TextEditingController(text: '原稿还在');
    c.selection = const TextSelection(baseOffset: 2, extentOffset: 2);
    insertDictation(c, '语音');
    expect(c.text, '原稿语音还在');
    expect(c.selection.baseOffset, 4);
    c.selection = const TextSelection(baseOffset: 4, extentOffset: 2);
    insertDictation(c, '🎧');
    expect(c.text, '原稿🎧还在');
    expect(c.selection.baseOffset, 4);
    c.text = '尾部';
    insertDictation(c, '追加');
    expect(c.text, '尾部追加');
    c.dispose();
  });

  testWidgets(
    'switching providers keeps separate secure keys, removal affects only one',
    (tester) async {
      final store = TestStore();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: VoiceSettings(store: store)),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'ds-test');
      await tester.tap(find.text('保存并使用'));
      await tester.pumpAndSettle();
      expect((await VoiceConfig.load(store)).directChat, true);
      await tester.tap(find.text('豆包'));
      await tester.pumpAndSettle();
      expect(find.text('ds-test'), findsNothing);
      await tester.enterText(find.byType(TextField), 'db-test');
      await tester.tap(find.text('保存并使用'));
      await tester.pumpAndSettle();
      expect((await VoiceConfig.load(store)).provider, SpeechProvider.doubao);
      expect((await VoiceConfig.load(store)).directChat, false);
      await tester.tap(find.text('清除本机保存的豆包密钥'));
      await tester.pumpAndSettle();
      expect((await VoiceConfig.load(store)).keys, {
        SpeechProvider.deepseek: 'ds-test',
      });
      expect(Prefs().showVoiceAssistant, true);
      await tester.ensureVisible(find.text('显示悬浮麦克风'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('显示悬浮麦克风'));
      await tester.pumpAndSettle();
      expect(Prefs().showVoiceAssistant, false);
    },
  );

  late _Recorder recorder;
  late int calls;
  late bool cancelled;
  late String? result;
  late bool? asked;
  Future<void> start(WidgetTester tester, {bool permission = true}) async {
    recorder = _Recorder()..permission = permission;
    calls = 0;
    cancelled = false;
    result = null;
    asked = null;
    final engine = DeepSeekSpeech(
      'mock',
      client: MockClient((request) async {
        calls++;
        return http.Response.bytes(utf8.encode('{"text":"请翻译"}'), 200);
      }),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RecordingPane(
            config: const VoiceConfig(),
            recorder: recorder,
            engine: engine,
            onCancel: () => cancelled = true,
            onResult: (text, ask) {
              result = text;
              asked = ask;
            },
          ),
        ),
      ),
    );
    await tester.pump();
    if (permission) {
      recorder.pcm.add(Uint8List(32000));
      await tester.pump();
    }
  }

  testWidgets(
    'assistant distinguishes ask from edit-first and plain dictation',
    (tester) async {
      await start(tester);
      expect(calls, 0);
      await tester.tap(find.text('停止录音'));
      await tester.pump();
      expect(calls, 0);
      await tester.tap(find.text('发送给DeepSeek转文字'));
      await tester.pump();
      expect(calls, 1);
      expect(result, '请翻译');
      expect(asked, false);
      expect(recorder.disposed, true);
    },
  );

  testWidgets(
    'declined permission, cancelled and backgrounded recordings never upload',
    (tester) async {
      await start(tester, permission: false);
      expect(find.textContaining('允许阅读器使用麦克风'), findsOneWidget);
      expect(calls, 0);
      expect(recorder.disposed, true);
      await tester.pumpWidget(const SizedBox.shrink());
      await start(tester);
      await tester.tap(find.text('取消'));
      await tester.pump();
      expect(cancelled, true);
      expect(recorder.disposed, true);
      expect(calls, 0);
      await tester.pumpWidget(const SizedBox.shrink());
      await start(tester);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await tester.pump();
      expect(cancelled, true);
      expect(recorder.disposed, true);
      expect(calls, 0);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    },
  );

  testWidgets('closing during recognition ignores late transcripts', (
    tester,
  ) async {
    final mic = _Recorder();
    final response = Completer<http.Response>();
    final engine = DeepSeekSpeech(
      'test',
      client: MockClient((_) => response.future),
    );
    var results = 0;
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(navigatorKey: navigator, home: const Scaffold()),
    );
    unawaited(
      showDialog<void>(
        context: navigator.currentContext!,
        builder: (_) => AlertDialog(
          content: SizedBox(
            width: 360,
            child: RecordingPane(
              config: const VoiceConfig(),
              recorder: mic,
              engine: engine,
              onCancel: () {},
              onResult: (_, _) => results++,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    mic.pcm.add(Uint8List(3200));
    await tester.pump();
    await tester.tap(find.text('停止录音'));
    await tester.pump();
    await tester.tap(find.text('发送给DeepSeek转文字'));
    await tester.pump();
    expect(find.text('正在识别…'), findsOneWidget);
    navigator.currentState!.pop();
    response.complete(http.Response('{"text":"late"}', 200));
    await tester.pumpAndSettle();
    expect(results, 0);
    expect(mic.disposed, true);
  });

  testWidgets(
    'a cancelled local Doubao recording never opens the realtime socket',
    (tester) async {
      var connections = 0;
      final engine = DoubaoSpeech(
        'local-only',
        connect: (_, _, _) async {
          connections++;
          throw StateError('must stay offline');
        },
      );
      addTearDown(engine.close);
      final mic = _Recorder();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: RecordingPane(
              config: const VoiceConfig(
                provider: SpeechProvider.doubao,
                keys: {SpeechProvider.doubao: 'test'},
              ),
              recorder: mic,
              engine: engine,
              onCancel: () {},
              onResult: (_, _) => fail('unrequested transcript'),
            ),
          ),
        ),
      );
      await tester.pump();
      mic.pcm.add(Uint8List(32000));
      await tester.pump();
      expect(connections, 0);
      await tester.tap(find.text('停止录音'));
      await tester.pumpAndSettle();
      expect(find.text('发送给豆包转文字'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pump();
      expect(connections, 0);
    },
  );
  testWidgets(
    'Doubao submits one in-memory WAV after consent and queries without audio',
    (tester) async {
      final requests = <http.Request>[];
      final mic = _Recorder();
      final engine = DoubaoRecordedSpeech(
        'mock',
        client: MockClient((request) async {
          requests.add(request);
          return http.Response.bytes(
            utf8.encode(
              requests.length == 1 ? '{}' : '{"result":{"text":"录音结果"}}',
            ),
            200,
            headers: {
              'X-Api-Status-Code': '20000000',
              if (requests.length == 1) 'X-Tt-Logid': 'test-trace-01',
            },
          );
        }),
      );
      addTearDown(engine.close);
      final results = <(String, bool)>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: RecordingPane(
              config: const VoiceConfig(
                provider: SpeechProvider.doubao,
                keys: {SpeechProvider.doubao: 'mock'},
              ),
              recorder: mic,
              engine: engine,
              onCancel: () => fail('unexpected cancellation'),
              onResult: (text, ask) => results.add((text, ask)),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(mic.starts, 1);
      expect(find.text('选择音频文件'), findsNothing);
      // Multiple callbacks and Base64 boundaries, with nonzero samples.
      final samples = Uint8List.fromList(List.generate(132000, (i) => i % 251));
      mic.pcm.add(Uint8List.sublistView(samples, 0, 6000));
      mic.pcm.add(Uint8List.sublistView(samples, 6000));
      await tester.pump();
      expect(requests, isEmpty);
      await tester.tap(find.text('停止录音'));
      await tester.pumpAndSettle();
      expect(requests, isEmpty);
      await tester.tap(find.text('发送给豆包转文字'));
      await tester.pump();
      final request = requests.single;
      expect(
        request.url.toString(),
        'https://openspeech.bytedance.com/api/v3/auc/bigmodel/submit',
      );
      expect(request.headers['X-Api-Resource-Id'], 'volc.seedasr.auc');
      expect(request.headers['X-Api-Sequence'], '-1');
      expect(request.headers['X-Api-Key'], 'mock');
      expect(request.followRedirects, isFalse);
      expect(request.headers['X-Tt-Logid'], isNull);
      expect(request.headers['X-Api-Request-Id'], isNotEmpty);
      final payload = jsonDecode(utf8.decode(request.bodyBytes));
      expect(payload['user'], {'uid': '豆包语音'});
      expect(payload['request'], {
        'model_name': 'bigmodel',
        'enable_itn': true,
        'enable_punc': true,
        'enable_ddc': true,
        'show_utterances': false,
      });
      final audio = payload['audio'] as Map;
      expect(audio.keys, unorderedEquals(['data', 'format']));
      expect(audio['format'], 'wav');
      final bytes = base64Decode(audio['data'] as String);
      expect(ascii.decode(bytes.sublist(0, 4)), 'RIFF');
      expect(ascii.decode(bytes.sublist(8, 12)), 'WAVE');
      final header = ByteData.sublistView(bytes);
      expect(header.getUint16(22, Endian.little), 1);
      expect(header.getUint32(24, Endian.little), 16000);
      expect(header.getUint16(34, Endian.little), 16);
      expect(header.getUint32(40, Endian.little), samples.length);
      expect(Uint8List.sublistView(bytes, 44), samples);
      expect(results, isEmpty);
      await tester.pump(const Duration(seconds: 1));
      expect(requests, hasLength(2));
      final query = requests.last;
      expect(
        query.url.toString(),
        'https://openspeech.bytedance.com/api/v3/auc/bigmodel/query',
      );
      expect(query.method, 'POST');
      expect(query.headers['X-Api-Key'], 'mock');
      expect(query.headers['X-Api-Resource-Id'], 'volc.seedasr.auc');
      expect(query.headers['X-Api-Sequence'], isNull);
      expect(
        query.headers['X-Api-Request-Id'],
        request.headers['X-Api-Request-Id'],
      );
      expect(query.headers['X-Tt-Logid'], 'test-trace-01');
      expect(query.body, '{}');
      expect(results, [('录音结果', false)]);
      expect(mic.disposed, isTrue);
    },
  );

  Future<void> mountLive(
    WidgetTester tester,
    _Recorder mic,
    _LiveSocket socket,
    List<(String, bool)> results,
  ) async {
    final engine = DoubaoSpeech('mock', connect: socket.connect);
    addTearDown(engine.close);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RecordingPane(
            key: UniqueKey(),
            config: const VoiceConfig(
              provider: SpeechProvider.doubao,
              keys: {SpeechProvider.doubao: 'mock'},
              doubaoMode: SpeechMode.realtime,
            ),
            recorder: mic,
            engine: engine,
            onCancel: () {},
            onResult: (text, ask) => results.add((text, ask)),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('开始实时转写'), findsOneWidget);
    expect(mic.permissionChecks, 0);
    expect(mic.starts, 0);
    expect(socket.connections, 0);
  }

  testWidgets(
    'live Doubao shows partials while recording and only inserts acknowledged final text',
    (tester) async {
      final mic = _Recorder();
      final socket = _LiveSocket();
      final results = <(String, bool)>[];
      await mountLive(tester, mic, socket, results);
      await tester.tap(find.text('开始实时转写'));
      await tester.pump();
      expect(socket.types, ['session.create']);
      expect(mic.starts, 0);
      socket.emit('session.created');
      await tester.pump();
      expect(mic.starts, 1);
      mic.pcm.add(Uint8List(1800));
      await tester.pump();
      expect(socket.types, ['session.create', 'input_audio_buffer.append']);
      socket.emit('conversation.item.input_audio_transcription.partial', {
        'item_id': '1',
        'partial_transcript': '你好',
      });
      await tester.pump(); // Deliver the asynchronous socket event.
      await tester.pump(); // Render the scheduled frame before stopping.
      expect(find.text('你好'), findsOneWidget);
      expect(find.text('停止录音'), findsOneWidget);
      expect(find.text('发送给豆包转文字'), findsNothing);
      expect(results, isEmpty);
      await tester.tap(find.text('停止录音'));
      await tester.pump();
      expect(socket.types, [
        'session.create',
        'input_audio_buffer.append',
        'input_audio_buffer.append',
        'session.close',
      ]);
      socket.emit('conversation.item.input_audio_transcription.completed', {
        'item_id': '1',
        'transcript': '你好。',
      });
      await tester.pump();
      expect(results, isEmpty);
      socket.emit('session.closed');
      await tester.pump();
      expect(results, [('你好。', false)]);
      expect(mic.disposed, isTrue);
      expect(socket.received.isClosed, isTrue);
    },
  );

  testWidgets(
    'no live connection on cancel or denied permission, late responses cannot insert',
    (tester) async {
      for (final stage in [
        'ready',
        'denied',
        'connecting',
        'speaking',
        'finishing',
      ]) {
        final mic = _Recorder()..permission = stage != 'denied';
        final socket = _LiveSocket();
        final results = <(String, bool)>[];
        await mountLive(tester, mic, socket, results);
        if (stage != 'ready') {
          await tester.tap(find.text('开始实时转写'));
          await tester.pump();
        }
        if (stage == 'speaking' || stage == 'finishing') {
          socket.emit('session.created');
          await tester.pump();
          mic.pcm.add(Uint8List(1600));
          await tester.pump();
          if (stage == 'finishing') {
            await tester.tap(find.text('停止录音'));
            await tester.pump();
          }
          socket.emit('conversation.item.input_audio_transcription.completed', {
            'item_id': '1',
            'transcript': '迟到',
          });
        }
        if (stage == 'denied') {
          expect(find.textContaining('允许阅读器使用麦克风'), findsOneWidget);
        } else {
          await tester.tap(find.text('取消'));
        }
        await tester.pump();
        expect(results, isEmpty);
        expect(
          socket.connections,
          stage == 'ready' || stage == 'denied' ? 0 : 1,
        );
        if (stage == 'connecting') expect(mic.starts, 0);
        if (stage == 'speaking') {
          expect(socket.types, isNot(contains('session.close')));
        }
        if (stage != 'ready') expect(mic.disposed, isTrue);
        if (socket.connections != 0) expect(socket.received.isClosed, isTrue);
      }
    },
  );

  testWidgets(
    '2 minute cap keeps the recording offline until explicit consent',
    (tester) async {
      await start(tester);
      recorder.pcm.add(Uint8List(maxPcmBytes));
      await tester.pumpAndSettle();
      expect(calls, 0);
      expect(result, isNull);
      await tester.tap(find.text('发送给DeepSeek转文字'));
      await tester.pump();
      expect(calls, 1);
      expect(asked, false);
      expect(result, '请翻译');
    },
  );

  testWidgets(
    'failed preference write restores the native shortcut and clears stale cache',
    (tester) async {
      final saved = Prefs().prefs;
      addTearDown(() => Prefs().prefs = saved);
      Prefs().prefs = _RejectedShortcutWrite();
      final changes = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        VoiceShortcut.binding,
        (call) async {
          changes.add(call.arguments as String);
          return null;
        },
      );
      await expectLater(
        Prefs().saveVoiceShortcut(VoiceShortcut.parse('meta+alt+n')),
        throwsStateError,
      );
      expect(changes, ['meta+alt+n', 'meta+shift+k']);
      expect(Prefs().voiceShortcut!.code, 'meta+shift+k');
    },
    variant: const TargetPlatformVariant({TargetPlatform.macOS}),
  );

  testWidgets(
    'Mac menu chords enter the editor and cannot invoke a stale shortcut',
    (tester) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      final capture = <bool>[];
      bool reject = true;
      messenger.setMockMethodCallHandler(VoiceShortcut.binding, (call) async {
        if (call.method == 'capture') capture.add(call.arguments as bool);
        if (call.method == 'set' && reject) {
          throw PlatformException(code: 'invalid');
        }
        return null;
      });
      Future<void> native(String code) async {
        await messenger.handlePlatformMessage(
          VoiceShortcut.binding.name,
          const StandardMethodCodec().encodeMethodCall(MethodCall('key', code)),
          null,
        );
        await tester.pumpAndSettle();
      }

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: VoiceSettings(store: TestStore())),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('edit-voice-shortcut')));
      await tester.pumpAndSettle();
      await native('meta+q');
      expect(find.textContaining('窗口或编辑操作'), findsOneWidget);
      await native('meta+alt+9');
      expect(find.text('⌘ ⌥ 9'), findsOneWidget);
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(find.textContaining('保存失败'), findsOneWidget);
      expect(Prefs().voiceShortcut!.code, 'meta+shift+k');
      reject = false;
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(Prefs().voiceShortcut!.code, 'meta+alt+9');
      expect(capture, [true, false]);
      await native('meta+alt+7');
      expect(Prefs().voiceShortcut!.code, 'meta+alt+9');
    },
    variant: const TargetPlatformVariant({TargetPlatform.macOS}),
  );

  testWidgets(
    'hidden mic uses saved shortcuts on startup and handles corrupted or reserved preferences',
    (tester) async {
      final platform = defaultTargetPlatform;
      final mac = platform == TargetPlatform.macOS;
      final key = 'voiceShortcut.${platform.name}';
      SharedPreferences.setMockInitialValues({key: 'f12'});
      await Prefs().initPrefs();
      expect(Prefs().voiceShortcut!.activator.trigger, LogicalKeyboardKey.f12);
      expect(Prefs().showVoiceAssistant, isFalse);
      for (final bad in [
        'n',
        'shift+n',
        'control+control+n',
        'f13',
        'control+garbage',
        if (mac) ...[
          'meta+q',
          'meta+c',
          'meta+w',
        ] else ...[
          'meta+shift+k',
          'control+w',
          'control+f4',
          'alt+f4',
        ],
      ]) {
        expect(VoiceShortcut.load(bad)!.code, VoiceShortcut.standard!.code);
      }
      await Prefs().prefs.setBool(key, true);
      expect(Prefs().voiceShortcut!.code, VoiceShortcut.standard!.code);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.macOS,
      TargetPlatform.windows,
      TargetPlatform.linux,
    }),
  );

  testWidgets(
    'desktop shortcut opens once with the floating mic hidden, toggling persists',
    (tester) async {
      final mac = defaultTargetPlatform == TargetPlatform.macOS;
      final observer = VoiceRouteObserver();
      final store = TestStore();
      final messenger = tester.binding.defaultBinaryMessenger;
      final bindings = <String>[];
      final captures = <bool>[];
      messenger.setMockMethodCallHandler(VoiceShortcut.binding, (call) async {
        if (call.method == 'set') bindings.add(call.arguments as String);
        if (call.method == 'capture') captures.add(call.arguments as bool);
        return null;
      });
      MockStreamHandlerEventSink? menu;
      messenger.setMockStreamHandler(
        const EventChannel('anx/voice/shortcut'),
        MockStreamHandler.inline(
          onListen: (_, sink) {
            menu = sink;
          },
          onCancel: (_) {
            menu = null;
          },
        ),
      );
      FlutterSecureStorage.setMockInitialValues({});
      messenger.setMockMethodCallHandler(
        const MethodChannel('anx/voice-device'),
        (call) async => null,
      );
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            locale: const Locale('zh'),
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            navigatorObservers: [FlutterSmartDialog.observer, observer],
            builder: FlutterSmartDialog.init(
              builder: (_, child) =>
                  VoiceOverlay(observer: observer, child: child!),
            ),
            home: Scaffold(body: VoiceSettings(store: store)),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final mic = find.byIcon(Icons.mic_rounded);
      final toggle = find.text('显示悬浮麦克风');
      final dialog = find.byType(VoiceAssistantDialog);
      expect(Prefs().prefs.containsKey('showVoiceAssistant'), isFalse);
      expect(Prefs().showVoiceAssistant, isFalse);
      expect(mic, findsNothing);
      expect(menu != null, mac);
      expect(find.text(mac ? '⌘ ⇧ K' : 'Ctrl + Shift + K'), findsOneWidget);
      for (final visible in [true, false]) {
        await tester.tap(toggle);
        await tester.pumpAndSettle();
        expect(mic, visible ? findsOneWidget : findsNothing);
        await Prefs().initPrefs();
        expect(Prefs().showVoiceAssistant, visible);
        expect(Prefs().prefs.getBool('showVoiceAssistant'), visible);
      }
      expect(store.writes, 0);
      Future<void> press(LogicalKeyboardKey modifier) async {
        await tester.sendKeyDownEvent(modifier);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.keyK);
        await tester.sendKeyRepeatEvent(LogicalKeyboardKey.keyK);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.keyK);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyUpEvent(modifier);
        await tester.pumpAndSettle();
      }

      const cmd = LogicalKeyboardKey.metaLeft;
      const ctrl = LogicalKeyboardKey.controlLeft;
      await press(mac ? ctrl : cmd);
      expect(dialog, findsNothing);
      await press(mac ? cmd : ctrl);
      expect(dialog, findsOneWidget);
      await press(mac ? cmd : ctrl);
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();
      expect(dialog, findsNothing);
      expect(mic, findsNothing);

      Future<void> edit() async {
        await tester.tap(find.byKey(const ValueKey('edit-voice-shortcut')));
        await tester.pumpAndSettle();
        expect(find.text('设置语音助手快捷键'), findsOneWidget);
      }

      Future<void> tapText(String text) async {
        await tester.tap(find.text(text));
        await tester.pumpAndSettle();
      }

      final original = Prefs().voiceShortcut!.code;
      await edit();
      await press(mac ? cmd : ctrl);
      expect(dialog, findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
      await tester.pumpAndSettle();
      expect(find.textContaining('请同时按住'), findsOneWidget);
      await tester.sendKeyDownEvent(mac ? cmd : ctrl);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyW);
      await tester.sendKeyUpEvent(mac ? cmd : ctrl);
      await tester.pumpAndSettle();
      expect(find.textContaining('窗口或编辑操作'), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, '保存'))
            .onPressed,
        isNull,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.f8);
      await tester.pumpAndSettle();
      expect(find.text('F8'), findsOneWidget);
      await tapText('取消');
      expect(Prefs().voiceShortcut!.code, original);
      await edit();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyDownEvent(mac ? cmd : ctrl);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyR);
      await tester.sendKeyUpEvent(mac ? cmd : ctrl);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await tester.pumpAndSettle();
      expect(find.text(mac ? '⌘ ⌥ R' : 'Ctrl + Alt + R'), findsOneWidget);
      await tapText('保存');
      await Prefs().initPrefs();
      await tester.pumpAndSettle();
      final custom = mac ? 'meta+alt+r' : 'control+alt+r';
      expect(Prefs().voiceShortcut!.code, custom);
      expect(find.text(mac ? '⌘ ⌥ R' : 'Ctrl + Alt + R'), findsOneWidget);
      expect(mic, findsNothing);
      await press(mac ? cmd : ctrl);
      expect(dialog, findsNothing);
      await tester.sendKeyDownEvent(mac ? cmd : ctrl);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyR);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyUpEvent(mac ? cmd : ctrl);
      await tester.pumpAndSettle();
      expect(dialog, findsOneWidget);
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();
      await edit();
      await tapText('恢复默认');
      await tapText('保存');
      await tester.pumpAndSettle();
      expect(Prefs().voiceShortcut!.code, original);
      expect(
        Prefs().prefs.containsKey(
          'voiceShortcut.${defaultTargetPlatform.name}',
        ),
        isFalse,
      );
      expect(
        bindings,
        defaultTargetPlatform == TargetPlatform.windows
            ? isEmpty
            : equals([original, custom, original]),
      );
      expect(
        captures,
        mac ? equals([true, false, true, false, true, false]) : isEmpty,
      );
      await press(mac ? cmd : ctrl);
      expect(dialog, findsOneWidget);
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();
      if (mac) {
        menu!.success(true);
        menu!.success(true);
        await tester.pumpAndSettle();
        expect(dialog, findsOneWidget);
        await tester.tap(find.byTooltip('关闭'));
        await tester.pumpAndSettle();
        expect(dialog, findsNothing);
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      expect(menu, isNull);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.macOS,
      TargetPlatform.windows,
      TargetPlatform.linux,
    }),
  );

  testWidgets(
    'mobile defaults to a visible mic and respects an explicit opt-out',
    (tester) async {
      expect(Prefs().showVoiceAssistant, isTrue);
      Prefs().showVoiceAssistant = false;
      await Prefs().initPrefs();
      expect(Prefs().showVoiceAssistant, isFalse);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

  testWidgets(
    'global mic works across routes, shortcut opens once, no eager permission',
    (tester) async {
      final observer = VoiceRouteObserver();
      FlutterSecureStorage.setMockInitialValues({});
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('anx/voice-device'),
        (call) async => null,
      );
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            navigatorObservers: [FlutterSmartDialog.observer, observer],
            builder: FlutterSmartDialog.init(
              builder: (_, child) =>
                  VoiceOverlay(observer: observer, child: child!),
            ),
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => const Scaffold(body: Text('下一页')),
                    ),
                  ),
                  child: const Text('跳转'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final mic = find.byIcon(Icons.mic_rounded);
      expect(mic, findsOneWidget);
      final position = tester.getCenter(mic);
      await tester.drag(mic, const Offset(-140, 65));
      await tester.pumpAndSettle();
      expect(tester.getCenter(mic).dx, lessThan(position.dx));
      await tester.tap(mic);
      await tester.pumpAndSettle();
      expect(find.byType(VoiceAssistantDialog), findsOneWidget);
      expect(find.byType(RecordingPane), findsNothing);
      expect(mic, findsNothing);
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('跳转'));
      await tester.pumpAndSettle();
      expect(mic, findsOneWidget);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await tester.pumpAndSettle();
      expect(find.byType(VoiceAssistantDialog), findsOneWidget);
      expect(find.text('配置语音输入'), findsOneWidget);
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'DeepSeek proposals require explicit confirmation in the assistant',
    (tester) async {
      final store = TestStore();
      await const VoiceConfig(keys: {SpeechProvider.deepseek: 'test-key'})
          .save(store);
      Prefs().setShowHint(HintKey.aiDataSharingConsent, false);
      int requests = 0;
      await http.runWithClient(
        () async {
          await tester.pumpWidget(
            ProviderScope(
              child: MaterialApp(
                locale: const Locale('zh'),
                localizationsDelegates: L10n.localizationsDelegates,
                supportedLocales: L10n.supportedLocales,
                home: Scaffold(
                  body: VoiceAssistantDialog(
                    store: store,
                    startListening: false,
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.byKey(const ValueKey('web-search')), findsOneWidget);
          for (final choice in ['不修改', '确认修改']) {
            await tester.enterText(find.byType(TextField), '把字号调大一点');
            await tester.tap(find.byTooltip('提问'));
            await tester.pumpAndSettle();
            expect(find.textContaining('1.4 → 1.5'), findsOneWidget);
            expect(Prefs().bookStyle.fontSize, 1.4);
            await tester.tap(find.text(choice));
            await tester.pumpAndSettle();
            expect(Prefs().bookStyle.fontSize, choice == '不修改' ? 1.4 : 1.5);
          }
        },
        () => MockClient((request) async {
          requests++;
          expect(
            request.url.toString(),
            'https://api.deepseek.com/v1/chat/completions',
          );
          expect(request.headers['authorization'], 'Bearer test-key');
          expect(
            jsonDecode(utf8.decode(request.bodyBytes))['model'],
            'deepseek-flash',
          );
          return http.Response.bytes(
            utf8.encode(
              jsonEncode({
                'id': '1',
                'object': 'chat.completion',
                'model': 'deepseek-flash',
                'created': 1,
                'choices': [
                  {
                    'index': 0,
                    'finish_reason': 'stop',
                    'message': {
                      'role': 'assistant',
                      'content': '{"setting":"fontSize","value":"up"}',
                    },
                  },
                ],
              }),
            ),
            200,
            headers: {'content-type': 'application/json'},
          );
        }),
      );
      expect(requests, 2);
    },
  );

  testWidgets(
    'selection remains opt-in and declining AI consent keeps the question',
    (tester) async {
      await Prefs().saveAiPrivacy({AiData.bookText});
      final store = TestStore();
      await const VoiceConfig(keys: {SpeechProvider.deepseek: 'test-key'})
          .save(store);
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            locale: const Locale('zh'),
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: Scaffold(
              body: VoiceAssistantDialog(
                store: store,
                excerpt: '选文',
                startListening: false,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
        false,
      );
      await tester.tap(find.text('提问时附上选文'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '我的问题');
      await tester.tap(find.byTooltip('提问'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('使用第三方 AI 服务'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(find.text('我的问题'), findsOneWidget);
      expect(Prefs().themeMode, ThemeMode.system);
    },
  );
}
