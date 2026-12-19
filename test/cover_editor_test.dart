import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/models/ai_provider.dart';
import 'package:anx_reader/models/book.dart';
import 'package:anx_reader/service/book_cover.dart';
import 'package:anx_reader/widgets/bookshelf/cover_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'cover_generation_test.dart' show ark, openAI, artwork, coverPng;

void main() {
  late List<PreparedCover> saved;
  late List<http.Request> sent;
  late File input;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await Prefs().initPrefs();
    saved = [];
    sent = [];
    final dir = await Directory.systemTemp.createTemp('test-cover-dialog-');
    input = await File('${dir.path}/cover.png').writeAsBytes(coverPng());
    addTearDown(() => dir.delete(recursive: true));
  });

  Future<void> press(WidgetTester tester, String title) async {
    final item = find.text(title).last;
    await tester.ensureVisible(item);
    await tester.pump(const Duration(milliseconds: 280));
    await tester.tap(item);
    await tester.pump(const Duration(milliseconds: 300));
  }

  Future<void> start(
    WidgetTester tester, {
    List<AiProvider> providers = const [openAI, ark],
    Future<http.Response> Function()? response,
    bool mobile = false,
  }) async {
    await tester.binding.setSurfaceSize(
      mobile ? const Size(360, 650) : const Size(1060, 806),
    );
    addTearDown(() => tester.binding.setSurfaceSize(null));
    Prefs().saveAiProviders(providers);
    Prefs().selectedAiService = 'chat';
    final book = Book.mock().copyWith(
      title: '东风',
      author: '测试作者',
      description: '绝密内容',
      coverPath: 'cover/absent.png',
      filePath: 'file/book.epub',
    );
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (_) => CoverEditor(
                    book: book,
                    pickCover: () async => input,
                    onApply: (preview) async {
                      saved.add(preview);
                    },
                    clientFactory: () => MockClient((r) async {
                      sent.add(r);
                      return response == null ? artwork() : await response();
                    }),
                  ),
                ),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ),
    );
    await press(tester, '打开');
    await tester.pumpAndSettle();
    expect(find.text('当前封面'), findsOneWidget);
  }

  Future<void> waitPreview(WidgetTester tester) async {
    for (int i = 0; i < 100 && find.text('新封面预览').evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 12)),
      );
      await tester.pump(const Duration(milliseconds: 40));
    }
    expect(find.text('新封面预览'), findsOneWidget);
    expect(saved, isEmpty);
  }

  testWidgets(
    'automatic choice only fetches account model IDs until generation is confirmed',
    (tester) async {
      await start(
        tester,
        response: () async => sent.length == 1
            ? http.Response(
                '{"data":[{"id":"gpt-image-probe"},{"id":"gpt-text"}]}',
                200,
              )
            : artwork(),
      );
      await press(tester, 'AI 生成');
      expect(sent, isEmpty);
      await press(tester, '自动选择');
      await tester.pumpAndSettle();
      expect(sent.single.method, 'GET');
      expect(sent.single.body, isEmpty);
      expect(find.text('gpt-image-probe'), findsOneWidget);
      await press(tester, '生成封面');
      await waitPreview(tester);
      expect(sent, hasLength(2));
      expect(
        jsonDecode(utf8.decode(sent.last.bodyBytes))['model'],
        'gpt-image-probe',
      );
      await tester.tap(find.byTooltip('放大预览'));
      await tester.pumpAndSettle();
      expect(find.byType(InteractiveViewer), findsOneWidget);
      await tester.tap(find.byTooltip('关闭预览'));
      await tester.pumpAndSettle();
      expect(saved, isEmpty);
      await press(tester, '取消');
    },
  );

  testWidgets(
    'local preview remains local, cancellation and explicit use are separate on mobile',
    (tester) async {
      await start(tester, mobile: true);
      await press(tester, '选择本机图片');
      await waitPreview(tester);
      await press(tester, 'AI 生成');
      expect(find.text('当前封面'), findsOneWidget);
      await press(tester, '本机图片');
      expect(find.text('新封面预览'), findsOneWidget);
      await press(tester, '取消');
      await tester.pumpAndSettle();
      expect(saved, isEmpty);
      expect(sent, isEmpty);
      await press(tester, '打开');
      await press(tester, '选择本机图片');
      await waitPreview(tester);
      await press(tester, '使用此封面');
      await tester.pumpAndSettle();
      expect(saved, hasLength(1));
      expect(sent, isEmpty);
      expect(find.byType(CoverEditor), findsNothing);
    },
  );

  testWidgets(
    'choose image provider, custom endpoint ID and edit the full outbound prompt before generation',
    (tester) async {
      await start(tester);
      await press(tester, 'AI 生成');
      await tester.pumpAndSettle();
      final prompt = find.byKey(const ValueKey('cover-prompt'));
      expect(tester.widget<TextField>(prompt).controller!.text, contains('东风'));
      expect(
        tester.widget<TextField>(prompt).controller!.text,
        contains('测试作者'),
      );
      expect(
        tester.widget<TextField>(prompt).controller!.text,
        isNot(contains('绝密内容')),
      );
      await press(tester, '我的 GPT');
      await press(tester, '豆包');
      await tester.pumpAndSettle();
      expect(find.textContaining('ark.cn-beijing.volces.com'), findsOneWidget);
      await press(tester, 'doubao-seedream-5-5-261028');
      await press(tester, '自定义模型或接入点 ID');
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, 'ep-test');
      await tester.enterText(prompt, '仅绘制水墨竹林');
      expect(sent, isEmpty);
      await press(tester, '生成封面');
      await waitPreview(tester);
      final request = sent.single;
      expect(request.headers['Authorization'], 'Bearer key-ark');
      final body = jsonDecode(utf8.decode(request.bodyBytes));
      expect(body['prompt'], '仅绘制水墨竹林');
      expect(body['model'], 'ep-test');
      expect(Prefs().selectedAiService, openAI.id);
      await press(tester, '使用此封面');
      await tester.pumpAndSettle();
      expect(saved, hasLength(1));
      expect(sent, hasLength(1));
    },
  );

  testWidgets(
    'stopping on a small screen rejects late artwork, no implicit request or save',
    (tester) async {
      final pending = Completer<http.Response>();
      await start(tester, mobile: true, response: () => pending.future);
      await press(tester, 'AI 生成');
      await press(tester, '生成封面');
      expect(sent, hasLength(1));
      await press(tester, '停止生成');
      pending.complete(artwork());
      await tester.pumpAndSettle();
      expect(find.text('新封面预览'), findsNothing);
      expect(find.text('当前封面'), findsOneWidget);
      expect(saved, isEmpty);
      await press(tester, '取消');
      await tester.pumpAndSettle();
      expect(sent, hasLength(1));
    },
  );

  testWidgets('switching endpoints clears temporary key, never persists it', (
    tester,
  ) async {
    await start(tester, providers: [openAI.copyWith(apiKeys: [])]);
    await press(tester, 'AI 生成');
    await tester.enterText(find.byType(TextField).first, 'temp-only');
    await press(tester, 'OpenAI');
    await press(tester, '豆包 · 火山方舟');
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byType(TextField).first).controller!.text,
      isEmpty,
    );
    await press(tester, '生成封面');
    expect(sent, isEmpty);
    expect(find.textContaining('有效 API Key'), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, 'new-temporary');
    await press(tester, '生成封面');
    await waitPreview(tester);
    expect(sent.single.headers['authorization'], 'Bearer new-temporary');
    expect(
      jsonEncode(Prefs().getAiProviders()),
      isNot(contains('new-temporary')),
    );
    await press(tester, '取消');
    expect(saved, isEmpty);
  });
}
