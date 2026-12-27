import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/models/ai_provider.dart';
import 'package:anx_reader/page/settings_page/ai.dart';
import 'package:anx_reader/page/settings_page/ai_provider_detail_page.dart';
import 'package:anx_reader/providers/ai_providers.dart';
import 'package:anx_reader/service/ai/custom_ai_keys.dart';
import 'package:anx_reader/widgets/ai/provider_picker.dart';
import 'package:anx_reader/models/book.dart';
import 'package:anx_reader/service/book_cover.dart';
import 'package:anx_reader/widgets/bookshelf/cover_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'vault_session_test.dart' show TestStore;
import 'cover_generation_test.dart'
    show ark, openAI, artwork, coverPng, imageEvent;

void main() {
  late List<PreparedCover> saved;
  late List<http.Request> sent;
  late File input;
  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'aiPrivacy': ['readingInfo'],
    });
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
    String? imageProviderId = 'chat',
    String imageModel = 'user-selected',
  }) async {
    await tester.binding.setSurfaceSize(
      mobile ? const Size(360, 650) : const Size(1060, 806),
    );
    addTearDown(() => tester.binding.setSurfaceSize(null));
    Prefs().saveAiProviders(providers);
    Prefs().selectedAiService = 'chat';
    if (imageProviderId != null) {
      await Prefs().saveDefaultImageModel((
        providerId: imageProviderId,
        model: imageModel,
      ));
    }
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
          locale: const Locale('zh'),
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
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
    await tester.pumpAndSettle();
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
    'private cover prompts omit book details and reject a stale prefill',
    (tester) async {
      await start(tester);
      await press(tester, 'AI 生成');
      expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('cover-prompt')))
            .controller!
            .text,
        contains('东风'),
      );
      await Prefs().saveAiPrivacy({});
      await press(tester, '生成封面');
      await tester.pumpAndSettle();
      expect(sent, isEmpty);
      expect(find.textContaining('未获授权'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await start(tester);
      await press(tester, 'AI 生成');
      await press(tester, '生成封面');
      await waitPreview(tester);
      final body = utf8.decode(sent.single.bodyBytes);
      expect(body, isNot(contains('东风')));
      expect(body, isNot(contains('测试作者')));
    },
  );

  testWidgets(
    'phone uses optional WebP preset and editable art direction without overwriting prompt or changing the model',
    (tester) async {
      await start(
        tester,
        mobile: true,
        response: () async => http.Response(
          imageEvent('partial_image', 30) + imageEvent('completed', 42),
          200,
          headers: {'content-type': 'text/event-stream'},
        ),
      );
      await press(tester, 'AI 生成');
      final prompt = find.byKey(const ValueKey('cover-prompt'));
      await tester.enterText(prompt, '图书：东风');
      await press(tester, '生成参数');
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('cover-genre')), '东方水墨');
      await tester.enterText(find.byKey(const ValueKey('cover-scene')), '雪中孤城');
      tester.testTextInput.hide();
      await tester.pumpAndSettle();
      Future<void> tapControl(String id) async {
        final field = find.byKey(ValueKey(id));
        await Scrollable.ensureVisible(tester.element(field), alignment: .5);
        await tester.pumpAndSettle();
        await tester.tap(field);
        await tester.pumpAndSettle();
      }

      await tapControl('cover-封面文字-default');
      await press(tester, '由 AI 绘制书名和作者');
      await tester.pumpAndSettle();
      await tapControl('cover-webp-preset');
      await tester.pumpAndSettle();
      expect(find.textContaining('压缩质量  85%'), findsOneWidget);
      await tapControl('cover-中途预览-0');
      await press(tester, '最多 2 次');
      await tester.pumpAndSettle();
      await press(tester, '应用参数');
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(prompt).controller!.text, '图书：东风');
      expect(sent, isEmpty);
      await press(tester, '生成封面');
      await waitPreview(tester);
      final body = jsonDecode(utf8.decode(sent.single.bodyBytes));
      expect(body['model'], 'user-selected');
      expect(
        body['prompt'],
        allOf(
          contains('东方水墨'),
          contains('雪中孤城'),
          contains('原样排在封面'),
          isNot(contains('绝密内容')),
        ),
      );
      expect(body['output_format'], 'webp');
      expect(body['output_compression'], 85);
      expect(body['partial_images'], 2);
      expect(saved, isEmpty);
      await press(tester, '使用此封面');
      expect(saved, hasLength(1));
    },
  );

  for (final mobile in [true, false]) {
    testWidgets(
      'only AI settings selects a default, with unfiltered model discovery and no implicit generation (mobile $mobile)',
      (tester) async {
        await start(tester, imageProviderId: null, mobile: mobile);
        await press(tester, 'AI 生成');
        await tester.pumpAndSettle();
        final prompt = find.byKey(const ValueKey('cover-prompt'));
        await tester.enterText(prompt, '保留我的自定义提示词');
        expect(find.byType(AiProviderPicker), findsNothing);
        expect(find.byType(TextField), findsOneWidget);
        expect(find.text('自动选择'), findsNothing);
        expect(find.text('选择模型'), findsNothing);
        await press(tester, '生成封面');
        expect(sent, isEmpty);
        await press(tester, 'AI 设置');
        await tester.pumpAndSettle();
        expect(find.byType(AISettings), findsOneWidget);
        await press(tester, '默认生图模型');
        await tester.pumpAndSettle();
        await press(tester, '我的 GPT');
        await tester.pumpAndSettle();
        expect(Prefs().defaultImageModel, isNull);
        final requests = <http.Request>[];
        await http.runWithClient(
          () async {
            await press(tester, '获取模型列表');
            await tester.pumpAndSettle();
          },
          () => MockClient((r) async {
            requests.add(r);
            return http.Response(
              '{"data":[{"id":"arbitrary-v301"},{"id":"chat-only"},{"id":"vision-input","task_type":["VisualQuestionAnswering"]}]}',
              200,
            );
          }),
        );
        expect(requests.single.method, 'GET');
        expect(requests.single.url.path, '/v1/models');
        expect(requests.single.body, isEmpty);
        expect(find.text('vision-input'), findsOneWidget);
        await press(tester, 'arbitrary-v301');
        expect(Prefs().defaultImageModel, isNull);
        await press(tester, '设为默认生图模型');
        await tester.pumpAndSettle();
        expect(Prefs().defaultImageModel, (
          providerId: 'chat',
          model: 'arbitrary-v301',
        ));
        expect(find.text('我的 GPT · arbitrary-v301'), findsOneWidget);
        await tester.tap(find.byType(BackButton));
        await tester.pumpAndSettle();
        expect(tester.widget<TextField>(prompt).controller!.text, '保留我的自定义提示词');
        expect(find.byType(AiProviderPicker), findsNothing);
        expect(find.text('我的 GPT · arbitrary-v301'), findsOneWidget);
        expect(sent, isEmpty);
        await press(tester, '生成封面');
        await waitPreview(tester);
        expect(sent.single.method, 'POST');
        expect(
          jsonDecode(utf8.decode(sent.single.bodyBytes))['model'],
          'arbitrary-v301',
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
  }

  testWidgets(
    'cancel leaves the default untouched, then an arbitrary manual model can be saved in settings',
    (tester) async {
      await start(tester, mobile: true);
      await press(tester, 'AI 生成');
      await press(tester, 'AI 设置');
      await tester.pumpAndSettle();
      for (final cancel in [true, false]) {
        await press(tester, '默认生图模型');
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('ai-default-service')));
        await tester.pumpAndSettle();
        final choice = find.byKey(ValueKey('ai-choice-${ark.id}'));
        expect(choice.hitTestable(), findsOneWidget);
        await tester.tap(choice);
        await tester.pumpAndSettle();
        expect(tester.widget<TextField>(find.byType(TextField).last).controller!.text, isEmpty);
        await tester.enterText(
          find.byWidgetPredicate(
            (w) => w is TextField && w.decoration?.labelText == '输入模型名称',
          ),
          'ep-fresh',
        );
        await press(tester, cancel ? '取消' : '设为默认生图模型');
        await tester.pumpAndSettle();
        expect(
          Prefs().defaultImageModel?.model,
          cancel ? 'user-selected' : 'ep-fresh',
        );
        expect(Prefs().selectedAiService, openAI.id);
      }
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(find.text('豆包 · ep-fresh'), findsOneWidget);
      expect(find.byType(AiProviderPicker), findsNothing);
      expect(sent, isEmpty);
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
    'use the saved endpoint and key once and edit only the prompt in the cover dialog',
    (tester) async {
      await start(tester, imageProviderId: ark.id, imageModel: 'ep-test');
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
      expect(find.textContaining('ark.cn-beijing.volces.com'), findsOneWidget);
      expect(find.text('豆包 · ep-test'), findsOneWidget);
      expect(find.byType(AiProviderPicker), findsNothing);
      expect(find.byType(TextField), findsOneWidget);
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

  testWidgets(
    'mobile key link opens the existing supplier, returns with its saved key and keeps chat unchanged',
    (tester) async {
      final previous = CustomAiKeys.device;
      addTearDown(() => CustomAiKeys.device = previous);
      final store = TestStore();
      CustomAiKeys.device = CustomAiKeys(store);
      final profile = openAI.copyWith(
        id: '${customAiPrefix}fixture',
        url: 'https://gateway.invalid/a/v1/chat/completions',
        apiKeys: [],
      );
      await start(
        tester,
        mobile: true,
        providers: [openAI, profile],
        imageProviderId: profile.id,
      );
      await press(tester, 'AI 生成');
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsOneWidget);
      expect(find.text('API Key'), findsNothing);
      await press(tester, '生成封面');
      expect(sent, isEmpty);
      await press(tester, 'API 密钥');
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<AiProviderDetailPage>(find.byType(AiProviderDetailPage))
            .providerId,
        profile.id,
      );
      final key = find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.labelText == 'API Key',
      );
      expect(key.hitTestable(), findsOneWidget);
      await tester.enterText(key, 'secret-fixture');
      await press(tester, '保存');
      await tester.pumpAndSettle();
      expect(find.byType(AiProviderDetailPage), findsNothing);
      expect(sent, isEmpty);
      expect(store.writes, 1);
      expect(
        Prefs().prefs.getString('aiProviders'),
        isNot(contains('secret-fixture')),
      );
      expect(Prefs().selectedAiService, openAI.id);
      await press(tester, '生成封面');
      await waitPreview(tester);
      expect(sent.single.headers['authorization'], 'Bearer secret-fixture');
      expect(
        sent.single.url.toString(),
        'https://gateway.invalid/a/v1/images/generations',
      );
      expect(
        jsonDecode(utf8.decode(sent.single.bodyBytes))['model'],
        'user-selected',
      );
      expect(Prefs().defaultImageModel?.model, 'user-selected');
      await press(tester, '取消');
    },
  );

  testWidgets(
    'a provider error is shown without silent model fallback, retry or saved changes',
    (tester) async {
      await start(
        tester,
        imageModel: 'text-only',
        mobile: true,
        response: () async => http.Response.bytes(
          utf8.encode(
            '{"error":{"code":"not_supported","message":"该模型不支持生图"}}',
          ),
          400,
        ),
      );
      await press(tester, 'AI 生成');
      await press(tester, '生成封面');
      await tester.pumpAndSettle();
      expect(find.text('HTTP 400 · not_supported · 该模型不支持生图'), findsOneWidget);
      expect(
        jsonDecode(utf8.decode(sent.single.bodyBytes))['model'],
        'text-only',
      );
      expect(Prefs().defaultImageModel?.model, 'text-only');
      expect(saved, isEmpty);
      expect(find.text('新封面预览'), findsNothing);
    },
  );

  testWidgets('changing the default during a request discards its late image', (
    tester,
  ) async {
    final pending = Completer<http.Response>();
    await start(tester, response: () => pending.future);
    await press(tester, 'AI 生成');
    await press(tester, '生成封面');
    final registry = ProviderScope.containerOf(
      tester.element(find.byType(CoverEditor)),
      listen: false,
    ).read(aiProvidersProvider.notifier);
    expect(
      await registry.setDefaultImageModel((account: ark, model: 'next')),
      isTrue,
    );
    pending.complete(artwork());
    await tester.pumpAndSettle();
    expect(find.text('豆包 · next'), findsOneWidget);
    expect(find.text('新封面预览'), findsNothing);
    expect(sent, hasLength(1));
    expect(saved, isEmpty);
  });
}
