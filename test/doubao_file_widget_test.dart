import 'dart:async';
import 'dart:convert';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/page/settings_page/voice.dart';
import 'package:anx_reader/service/voice/config.dart';
import 'package:anx_reader/widgets/voice/file_recognition.dart';
import 'package:anx_reader/widgets/voice/recording.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'vault_session_test.dart' show TestStore;

const _link = 'https://media.example.org/file.mp3';
http.Response reply([String text = '']) => http.Response.bytes(
  utf8.encode(
    jsonEncode({
      'result': {'text': text},
    }),
  ),
  200,
  headers: {'x-api-status-code': '20000000'},
);

void main() {
  testWidgets(
    'no transport after closing during authorization or when the key is missing',
    (tester) async {
      for (final cancel in [true, false]) {
        final pending = Completer<String?>();
        int reads = 0, transports = 0;
        bool closed = false;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: DoubaoFilePane(
                key: UniqueKey(),
                onCancel: () => closed = true,
                loadApiKey: () {
                  reads++;
                  return pending.future;
                },
                clientFactory: () {
                  transports++;
                  return MockClient((_) async => reply());
                },
              ),
            ),
          ),
        );
        await tester.tap(find.text('音频链接'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), _link);
        expect(reads, 0);
        await tester.tap(find.text('发送给豆包识别'));
        await tester.pumpAndSettle();
        expect(reads, 1);
        if (cancel) await tester.tap(find.text('取消'));
        pending.complete(cancel ? 'fixture-key' : null);
        await tester.pumpAndSettle();
        expect(closed, cancel);
        if (!cancel) expect(find.textContaining('填写并保存豆包'), findsOneWidget);
        expect(transports, 0);
      }
    },
  );

  testWidgets(
    'the optional file tool lets users edit then insert into a draft',
    (tester) async {
      final requests = <http.Request>[];
      final draft = TextEditingController(text: '已有问题');
      addTearDown(draft.dispose);
      await http.runWithClient(
        () async {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: SingleChildScrollView(
                  child: SizedBox(
                    width: 290,
                    child: DoubaoFilePane(
                      loadApiKey: () async => 'fixture-key',
                      clientFactory: http.Client.new,
                      onCancel: () {},
                      onInsert: (text) => insertDictation(draft, text),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.byType(RecordingPane), findsNothing);
          expect(find.text('改用麦克风'), findsNothing);
          await tester.tap(find.text('音频链接'));
          await tester.pumpAndSettle();
          await tester.enterText(find.byType(TextField), _link);
          await tester.pumpAndSettle();
          expect(requests, isEmpty);
          await tester.tap(find.text('发送给豆包识别'));
          await tester.pumpAndSettle();
          expect(requests.map((r) => r.url.pathSegments.last), [
            'submit',
            'query',
          ]);
          expect(find.text('识别完成'), findsOneWidget);
          expect(
            tester.widget<TextField>(find.byType(TextField)).controller!.text,
            '转写原文',
          );
          expect(draft.text, '已有问题');
          await tester.enterText(find.byType(TextField), '更正后的原文');
          await tester.tap(find.text('插入草稿'));
          await tester.pumpAndSettle();
          expect(draft.text, '已有问题更正后的原文');
          expect(requests, hasLength(2));
        },
        () => MockClient((r) async {
          requests.add(r);
          return reply(requests.length == 2 ? '转写原文' : '');
        }),
      );
    },
  );

  testWidgets(
    'stopped request cannot replace a newer transcript, resume uses original task id',
    (tester) async {
      final pending = Completer<http.Response>();
      final requests = <http.Request>[];
      await http.runWithClient(
        () async {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: DoubaoFilePane(
                  loadApiKey: () async => 'fixture-key',
                  onCancel: () {},
                  clientFactory: http.Client.new,
                ),
              ),
            ),
          );
          await tester.tap(find.text('音频链接'));
          await tester.pumpAndSettle();
          await tester.enterText(find.byType(TextField), _link);
          await tester.tap(find.text('发送给豆包识别'));
          await tester.pump();
          expect(requests, hasLength(2));
          await tester.tap(find.text('停止查询'));
          await tester.pumpAndSettle();
          final id = requests.first.headers['X-Api-Request-Id'];
          expect(
            tester.widget<TextField>(find.byType(TextField)).controller!.text,
            id,
          );
          await tester.tap(find.text('查询结果'));
          await tester.pumpAndSettle();
          pending.complete(reply('上一轮'));
          await tester.pumpAndSettle();
          expect(requests.map((r) => r.url.pathSegments.last), [
            'submit',
            'query',
            'query',
          ]);
          expect(requests.last.headers['X-Api-Request-Id'], id);
          expect(
            tester.widget<TextField>(find.byType(TextField)).controller!.text,
            '当前结果',
          );
          expect(find.text('插入草稿'), findsNothing);
          expect(find.text('复制全文'), findsOneWidget);
        },
        () => MockClient((r) async {
          requests.add(r);
          if (requests.length == 2) return pending.future;
          return reply('当前结果');
        }),
      );
    },
  );

  testWidgets(
    'saving the default and opening standalone from settings needs no model or microphone',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      await Prefs().initPrefs();
      final store = TestStore();
      var calls = 0;
      Future<void> tap(String title) async {
        await tester.ensureVisible(find.text(title));
        await tester.pumpAndSettle();
        await tester.tap(find.text(title));
        await tester.pumpAndSettle();
      }

      await http.runWithClient(
        () async {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(body: VoiceSettings(store: store)),
            ),
          );
          await tester.pumpAndSettle();
          await tap('豆包');
          expect(
            tester
                .widget<SegmentedButton<SpeechMode>>(
                  find.byType(SegmentedButton<SpeechMode>),
                )
                .selected,
            {SpeechMode.recorded},
          );
          expect(find.text('录音文件'), findsNothing);
          expect(find.text('录完转文字'), findsOneWidget);
          expect(find.text('标准版 2.0'), findsOneWidget);
          expect(find.textContaining('无需音频链接'), findsOneWidget);
          await tap('边说边转文字');
          expect(find.byType(DropdownButton<DoubaoFileMode>), findsNothing);
          expect(find.textContaining('实时发送给豆包'), findsOneWidget);
          await tester.enterText(find.byType(TextField), 'fixture-key');
          await tap('保存并使用');
          expect((await VoiceConfig.load(store)).realtime, isTrue);
          await tap('录完转文字');
          await tap('保存并使用');
          expect((await VoiceConfig.load(store)).realtime, isFalse);
          expect(
            (await VoiceConfig.load(store)).doubaoFileMode,
            DoubaoFileMode.standard,
          );
          await tap('标准版 2.0');
          await tester.tap(find.text('极速版').last);
          await tester.pumpAndSettle();
          await tap('保存并使用');
          expect(
            (await VoiceConfig.load(store)).doubaoFileMode,
            DoubaoFileMode.flash,
          );
          await tap('用豆包转写已有音频或链接');
          expect(find.byType(RecordingPane), findsNothing);
          expect(find.textContaining('极速版需单独开通'), findsOneWidget);
          expect(find.text('选择音频文件'), findsOneWidget);
          expect(
            tester
                .widget<FilledButton>(
                  find.widgetWithText(FilledButton, '发送给豆包识别'),
                )
                .onPressed,
            isNull,
          );
          await tap('取消');
          expect(calls, 0);
          expect(find.byType(DoubaoFilePane), findsNothing);
        },
        () => MockClient((r) async {
          calls++;
          return reply();
        }),
      );
    },
  );
}
