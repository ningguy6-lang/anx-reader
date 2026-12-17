import 'dart:async';
import 'dart:convert';

import 'package:anx_reader/config/shared_preference_provider.dart';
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
  final pcm = StreamController<Uint8List>();
  @override
  Future<bool> hasPermission({bool request = true}) async => permission;
  @override
  Future<Stream<Uint8List>> startStream(RecordConfig config) async {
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
  Future<void> start(
    WidgetTester tester, {
    bool permission = true,
    bool canAsk = true,
  }) async {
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
            canAsk: canAsk,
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
      for (final action in ['说完，问 AI', '先改文字', '转成文字']) {
        await start(tester, canAsk: action != '转成文字');
        expect(calls, 0);
        await tester.tap(find.text(action));
        await tester.pump();
        expect(calls, 1);
        expect(result, '请翻译');
        expect(asked, action == '说完，问 AI');
        expect(recorder.disposed, true);
        await tester.pumpWidget(const SizedBox.shrink());
      }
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
              canAsk: true,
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
    await tester.tap(find.text('说完，问 AI'));
    await tester.pump();
    expect(find.text('正在识别…'), findsOneWidget);
    navigator.currentState!.pop();
    response.complete(http.Response('{"text":"late"}', 200));
    await tester.pumpAndSettle();
    expect(results, 0);
    expect(mic.disposed, true);
  });

  testWidgets('2 minute cap transcribes the draft without auto asking', (
    tester,
  ) async {
    await start(tester);
    recorder.pcm.add(Uint8List(maxPcmBytes));
    await tester.pump();
    expect(calls, 1);
    expect(asked, false);
    expect(result, '请翻译');
  });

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
