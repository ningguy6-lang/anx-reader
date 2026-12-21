import 'dart:async';
import 'dart:io';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/models/book.dart';
import 'package:anx_reader/page/book_player/epub_player.dart';
import 'package:anx_reader/page/reader_handle.dart';
import 'package:anx_reader/service/tts/models/tts_role.dart';
import 'package:anx_reader/service/tts/tts_handler.dart';
import 'package:anx_reader/widgets/reading_page/tts_fab.dart';
import 'package:anx_reader/widgets/reading_page/tts_speaker_control.dart';
import 'package:audio_service/audio_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Player extends Fake with Diagnosticable implements EpubPlayerState {
  @override
  final book = Book.mock();
  @override
  String get chapterTitle => 'sample';
  @override
  void ttsStop() {}
  @override
  Future<List<String>> ttsRolePreview() async => [];
  @override
  List<String?> get ttsRolePositions => ['p1'];
}

class _Reader extends ReaderHandle {
  _Reader() : super(1);
  @override
  String? get privacyKey => null;
  @override
  final player = _Player();
  @override
  bool get active => true;
  @override
  bool Function() capture() =>
      () => true;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('flutter_tts');
  const session = MethodChannel('com.ryanheise.audio_session');
  const sleep = MethodChannel('anx/tts');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final spoken = <String>[];
  final pending = <Completer<int>>[];

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await Prefs().initPrefs();
    messenger.setMockMethodCallHandler(session, (_) async => null);
    messenger.setMockMethodCallHandler(sleep, (_) async => null);
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'speak') {
        spoken.add(
          Platform.isAndroid ? call.arguments['text'] : call.arguments,
        );
        final gate = Completer<int>();
        pending.add(gate);
        return gate.future;
      }
      return 1;
    });
  });

  tearDown(() async {
    await TtsHandler().stop();
    for (final gate in pending) {
      if (!gate.isCompleted) gate.complete(1);
    }
    pending.clear();
    spoken.clear();
    messenger.setMockMethodCallHandler(session, null);
    messenger.setMockMethodCallHandler(sleep, null);
    messenger.setMockMethodCallHandler(channel, null);
  });

  testWidgets(
    'skips, speaker changes and a pending speaker picker respect the active book and its sleep timer',
    (tester) async {
      final handler = TtsHandler();
      final reader = _Reader();
      await handler.init(
        () async => 'one',
        () async => 'two',
        () async => '',
        reader: reader,
      );
      await handler.play();
      await tester.pump();
      expect(spoken, ['one']);
      handler.sleepTimer.start(const Duration(minutes: 2));
      await tester.pump(const Duration(seconds: 30));
      await handler.pause();
      await tester.pump(const Duration(seconds: 30));
      await handler.play();
      await tester.pump();
      await handler.playNext();
      await tester.pump();
      expect(spoken, ['one', 'one', 'two']);
      expect(handler.sleepTimer.remaining, isNotNull);
      final jumping = Completer<String>();
      final skip = handler.playSection(() => jumping.future);
      await tester.pump();
      await tester.pump(const Duration(minutes: 1));
      jumping.complete('three');
      await skip;
      await tester.pump();
      expect(handler.sleepTimer.remaining, isNull);
      expect(
        handler.playbackState.value.processingState,
        AudioProcessingState.idle,
      );
      expect(handler.isPlaying, isFalse);
      expect(spoken, ['one', 'one', 'two']);
      handler.detach(reader);

      // Keep the singleton and its audio session in the same fake clock.
      final nextBook = _Reader();
      await handler.init(
        () async => 'begin',
        () async => '',
        () async => '',
        reader: nextBook,
      );
      for (final end in ['stop', 'eof', 'detach']) {
        await handler.play();
        await tester.pump();
        handler.sleepTimer.start(const Duration(minutes: 1));
        switch (end) {
          case 'stop':
            await handler.stop();
          case 'eof':
            pending.last.complete(1);
          case 'detach':
            handler.detach(nextBook);
        }
        await tester.pump();
        expect(handler.sleepTimer.remaining, isNull, reason: end);
        expect(handler.playbackState.value.playing, isFalse, reason: end);
      }

      // Exercise both speaker controls against the same native output clock.
      await Prefs().saveTtsRoleMode('system', TtsRoleMode.direct);
      final characterBook = _Reader();
      await handler.init(
        () async => '林：“走吧。”',
        () async => '尾声。',
        () async => '',
        reader: characterBook,
      );
      const locale = Locale('zh', 'CN');
      final l = (await tester.runAsync(() => L10n.delegate.load(locale)))!;
      await tester.binding.setSurfaceSize(const Size(320, 500));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(
          locale: locale,
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: Scaffold(
            body: Stack(
              fit: StackFit.expand,
              children: [
                Align(
                  alignment: Alignment.topCenter,
                  child: TtsSpeakerControl(handler: handler),
                ),
                const Positioned(right: 16, bottom: 24, child: TtsFab()),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byTooltip(l.ttsChangeSpeaker), findsNothing);
      await handler.play();
      await tester.pumpAndSettle();
      expect(find.text(l.ttsRoleNarrator), findsOneWidget);
      await tester.tap(find.byType(FloatingActionButton));
      await tester.pumpAndSettle();
      expect(find.byTooltip(l.ttsSleepTimer), findsOneWidget);
      pending.last.complete(1);
      await tester.pumpAndSettle();
      expect(find.text('林'), findsOneWidget);
      expect(find.text('${l.ttsCurrentSpeaker} · 林'), findsOneWidget);
      await tester.tap(find.text('林'));
      await tester.pumpAndSettle();
      expect(handler.isPlaying, isFalse);
      expect(find.text('“走吧。”'), findsOneWidget);
      await tester.enterText(find.byType(TextField), '小杨');
      await tester.pumpAndSettle();
      await tester.tap(find.text('${l.ttsRoleAdd} · 小杨'));
      await tester.pumpAndSettle();
      expect(spoken.last, '林：');
      expect(handler.isPlaying, isTrue);
      pending.last.complete(1);
      await tester.pumpAndSettle();
      expect(spoken.last, '“走吧。”');
      expect(find.text('小杨'), findsOneWidget);
      await tester.tap(find.text('${l.ttsCurrentSpeaker} · 小杨'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ListTile, '林'));
      await tester.pumpAndSettle();
      expect(spoken.last, '林：');
      pending.last.complete(1);
      await tester.pumpAndSettle();
      expect(find.text('林'), findsOneWidget);
      await handler.pause();
      await tester.tap(find.text('林'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(CloseButton));
      await tester.pumpAndSettle();
      expect(handler.isPlaying, isFalse);
      await handler.play();
      await tester.pumpAndSettle();
      final count = spoken.length;
      handler.sleepTimer.start(const Duration(minutes: 1));
      await tester.tap(find.text(l.ttsRoleNarrator));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(minutes: 1));
      await tester.tap(find.widgetWithText(ListTile, '林'));
      await tester.pumpAndSettle();
      expect(handler.isPlaying, isFalse);
      expect(spoken, hasLength(count));
      expect(find.byTooltip(l.ttsChangeSpeaker), findsNothing);
      handler.detach(characterBook);
    },
    skip: Platform.isLinux,
  );
}
