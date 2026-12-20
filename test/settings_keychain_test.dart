import 'dart:convert';
import 'dart:io';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/page/settings_page/conversion.dart';
import 'package:anx_reader/page/settings_page/narrate.dart';
import 'package:anx_reader/page/settings_page/voice.dart';
import 'package:anx_reader/service/convert_to_epub/pdf/config.dart';
import 'package:anx_reader/service/voice/config.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await Prefs().initPrefs();
  });

  testWidgets('macOS cloud TTS only checks the selected key on demand', (
    tester,
  ) async {
    Prefs().ttsService = 'doubao';
    const channel = MethodChannel('anx/tts-doubao-device');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      return 'fixture-tts';
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    Future<void> open() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(
            locale: Locale('en'),
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: Scaffold(body: NarrateSettings()),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    await open();
    await open();
    final check = find.text('Check saved key');
    await tester.ensureVisible(check);
    expect(calls, isEmpty);
    await tester.tap(check);
    await tester.pumpAndSettle();
    expect(calls, ['read']);
    await open();
    expect(find.byIcon(Icons.verified_user_outlined), findsOneWidget);
    expect(find.text('fixture-tts'), findsNothing);
    expect(calls, ['read']);
  }, skip: !Platform.isMacOS);

  for (final voice in [false, true]) {
    final kind = voice ? 'voice' : 'conversion';
    testWidgets(
      'macOS $kind settings never query Keychain on entry or re-entry',
      (tester) async {
        final channel = MethodChannel('anx/$kind-device');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        final calls = <String>[];
        bool exists = true;
        bool denied = true;
        messenger.setMockMethodCallHandler(channel, (call) async {
          calls.add(call.method);
          if (call.method == 'delete') {
            exists = false;
            return null;
          }
          if (!exists) return null;
          if (call.method != 'read') throw StateError('unexpected change');
          if (denied) throw PlatformException(code: 'denied');
          return jsonEncode(
            voice
                ? {
                    'provider': 'doubao',
                    'doubao': 'fixture-voice',
                    'doubaoMode': 'realtime',
                  }
                : {
                    'service': 'marker',
                    'url': 'https://convert.example.org/marker/upload',
                    'key': 'fixture-key',
                    'ask': false,
                  },
          );
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        Future<void> open() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: voice
                    ? const VoiceSettings()
                    : const ConversionSettings(),
              ),
            ),
          );
          await tester.pumpAndSettle();
        }

        await open();
        await open();
        expect(calls, isEmpty);
        expect(find.byType(TextField), findsNothing);
        if (voice) {
          await tester.tap(find.text('用豆包转写已有音频或链接'));
          await tester.pumpAndSettle();
          expect(find.text('选择音频文件'), findsOneWidget);
          await tester.tap(find.text('音频链接'));
          await tester.pumpAndSettle();
          await tester.enterText(find.byType(TextField), 'not a link');
          await tester.tap(find.text('发送给豆包识别'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('本机文件'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('取消'));
          await tester.pumpAndSettle();
          expect(calls, isEmpty);
        }
        await tester.tap(find.text(voice ? '读取并编辑语音设置' : '读取并编辑转换设置'));
        await tester.pumpAndSettle();
        expect(calls, ['read']);
        expect(find.byType(TextField), findsNothing);
        denied = false;
        await tester.tap(find.textContaining('重试'));
        await tester.pumpAndSettle();
        expect(calls.where((method) => method == 'read'), hasLength(2));
        void checkFields() {
          final field = tester.widget<TextField>(find.byType(TextField).last);
          expect(field.obscureText, isTrue);
          expect(field.controller!.text, isEmpty);
          expect(field.decoration!.hintText, contains('留空保持原密钥'));
          if (voice) {
            expect(
              tester
                  .widget<SegmentedButton<SpeechMode>>(
                    find.byType(SegmentedButton<SpeechMode>),
                  )
                  .selected,
              {SpeechMode.realtime},
            );
          } else {
            expect(
              tester
                  .widget<TextField>(find.byType(TextField).first)
                  .controller!
                  .text,
              'https://convert.example.org/marker/upload',
            );
          }
        }

        checkFields();
        calls.clear();
        if (voice) {
          await tester.tap(find.text('录完转文字'));
          await tester.pumpAndSettle();
          expect(calls, isEmpty);
        }
        await open();
        checkFields();
        await open();
        checkFields();
        expect(calls, isEmpty);
        if (voice) {
          await const VoiceConfig().save();
        } else {
          await ConversionConfig.clear(ConversionConfig.device);
        }
        expect(calls, ['delete', 'read']);
        calls.clear();
        await open();
        expect(find.byType(TextField), findsWidgets);
        expect(find.textContaining('留空保持原密钥'), findsNothing);
        expect(calls, isEmpty);
      },
      skip: !Platform.isMacOS,
    );
  }
}
