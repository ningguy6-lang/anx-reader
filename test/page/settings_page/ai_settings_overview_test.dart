import 'dart:async';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/page/search/settings_index.dart';
import 'package:anx_reader/page/settings_page/ai.dart';
import 'package:anx_reader/page/settings_page/ai/surface.dart';
import 'package:anx_reader/page/settings_page/ai_privacy.dart';
import 'package:anx_reader/page/settings_page/settings_page.dart';
import 'package:anx_reader/providers/ai_providers.dart';
import 'package:anx_reader/service/ai/privacy.dart';
import 'package:anx_reader/widgets/common/reader_component_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../ai_delivery_test.dart' show alice, bob;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final prefs = Prefs();
  late ProviderContainer container;
  setUpAll(() async {
    for (final lang in ['zh', 'en', 'ar']) {
      await L10n.delegate.load(Locale(lang));
    }
  });
  setUp(() async {
    SharedPreferences.setMockInitialValues({'aiRpm': 0});
    await prefs.initPrefs();
    prefs.saveAiProviders([alice, bob]);
    prefs.selectedAiService = alice.id;
    container = ProviderContainer();
    addTearDown(container.dispose);
  });

  Future<void> showPage(
    WidgetTester tester, {
    Size size = const Size(1080, 840),
    String language = 'zh',
    double scale = 1,
    bool ink = false,
    Widget? child,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          locale: Locale(language),
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          theme: !ink && scale > 1 ? ThemeData.dark() : ThemeData.light(),
          builder: (context, body) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: ReaderComponentTheme(ink: ink, child: body!),
          ),
          home: Scaffold(
            body:
                child ??
                const SettingsPageBody(
                  isMobile: false,
                  title: 'AI',
                  sections: AISettings(),
                ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder key(String id) => find.byKey(ValueKey(id));
  Future<void> tap(WidgetTester t, Finder item) async {
    expect(item, findsOneWidget);
    await t.ensureVisible(item);
    await t.pumpAndSettle();
    expect(item.hitTestable(), findsOneWidget);
    await t.tap(item);
    await t.pumpAndSettle();
  }

  Future<void> back(WidgetTester t) async {
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
  }

  for (final size in [
    const Size(1080, 870),
    const Size(640, 620),
    const Size(360, 740),
  ]) {
    testWidgets(
      'seven entries fit a single column on $size with one shared key action',
      (t) async {
        final account = alice.copyWith(
          title: '自定义 OpenAI',
          apiKeys: [],
          model: 'gpt-6.3-astra',
          url: 'https://hidden.invalid/v1/chat/completions?token=local-only',
        );
        prefs.saveAiProviders([account]);
        await prefs.saveDefaultImageModel((
          providerId: account.id,
          model: 'image-test',
        ));
        await prefs.saveAllAiSwitches(true);
        await showPage(t, size: size);
        expect(find.byType(AiSettingLink), findsNWidgets(7));
        expect(key('ai-setup-service').hitTestable(), findsOneWidget);
        expect(key('ai-setup-image'), findsNothing);
        expect(find.textContaining('hidden.invalid'), findsNothing);
        expect(find.textContaining('local-only'), findsNothing);
        expect(find.text('自定义 OpenAI · gpt-6.3-astra'), findsOneWidget);
        expect(find.text('自定义 OpenAI · image-test'), findsOneWidget);
        expect(find.text('所有用途已开启'), findsOneWidget);
        for (final id in [
          'ai-rpm',
          'ai-cache',
          'ai-settings-protocol',
          'settings-tool-approvals',
          'ai-test-service',
        ]) {
          expect(key(id), findsNothing);
        }
        double? x;
        double bottom = 0;
        for (final id in [
          'ai-chat-model',
          'ai-image-model',
          'ai-display',
          'ai-prompts',
          'ai-privacy',
          'ai-manage-tools',
          'ai-advanced',
        ]) {
          final rect = t.getRect(key(id));
          x ??= rect.left;
          expect(rect.left, x, reason: id);
          expect(rect.top, greaterThanOrEqualTo(bottom), reason: id);
          expect(rect.bottom, lessThanOrEqualTo(size.height), reason: id);
          bottom = rect.bottom;
        }
        expect(t.takeException(), isNull);
      },
    );
  }

  testWidgets('editing and cancelling never sends or changes either default', (
    t,
  ) async {
    await prefs.saveDefaultImageModel((providerId: bob.id, model: 'picture'));
    var sent = 0;
    await http.runWithClient(
      () async {
        await showPage(t);
        final registry = container.read(aiProvidersProvider.notifier);
        await tap(t, key('ai-chat-model'));
        await t.enterText(key('ai-model-name'), 'draft-a');
        await tap(t, key('ai-default-service'));
        await tap(t, key('ai-choice-B'));
        expect(
          t.widget<TextField>(key('ai-model-name')).controller!.text,
          bob.model,
        );
        await t.enterText(key('ai-model-name'), 'draft-b');
        await tap(t, key('ai-default-service'));
        await tap(t, key('ai-choice-A'));
        expect(
          t.widget<TextField>(key('ai-model-name')).controller!.text,
          'draft-a',
        );
        await tap(t, find.text('取消'));
        expect(registry.getSelectedProvider(), alice);
        expect(registry.getProviderById(bob.id), bob);
        await tap(t, key('ai-image-model'));
        await tap(t, key('ai-default-service'));
        await tap(t, key('ai-choice-A'));
        expect(
          t.widget<TextField>(key('ai-model-name')).controller!.text,
          isEmpty,
        );
        await tap(t, find.text('取消'));
        expect(prefs.defaultImageModel, (providerId: bob.id, model: 'picture'));
        expect(prefs.aiPrivacy.preset, AiPrivacyPreset.off);
        expect(sent, 0);
      },
      () => MockClient((request) async {
        sent++;
        return http.Response('unexpected', 400);
      }),
    );
  });

  testWidgets(
    'whitespace cannot commit a model and filtering is never an implicit save',
    (t) async {
      await showPage(t);
      await tap(t, key('ai-chat-model'));
      await t.enterText(key('ai-model-name'), '   ');
      await t.pumpAndSettle();
      expect(t.widget<FilledButton>(key('ai-save-model')).enabled, isFalse);
      await t.enterText(key('ai-model-name'), 'not-final');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await t.pumpAndSettle();
      expect(t.widget<FilledButton>(key('ai-save-model')).enabled, isTrue);
      expect(
        container.read(aiProvidersProvider.notifier).getSelectedProvider(),
        alice,
      );
      await back(t);
      expect(prefs.selectedAiService, alice.id);
    },
  );

  testWidgets('image reset is confirmed and leaves chat unchanged', (t) async {
    await prefs.saveDefaultImageModel((providerId: bob.id, model: 'cover'));
    await showPage(t);
    await tap(t, key('ai-image-model'));
    await tap(t, key('ai-clear-image'));
    await tap(t, find.text('取消'));
    expect(prefs.defaultImageModel?.model, 'cover');
    await tap(t, key('ai-image-model'));
    await tap(t, key('ai-clear-image'));
    await tap(t, find.text('确认'));
    expect(prefs.defaultImageModel, isNull);
    expect(
      container.read(aiProvidersProvider.notifier).getSelectedProvider(),
      alice,
    );
    expect(find.textContaining('用于生成图书封面'), findsOneWidget);
  });

  testWidgets(
    'current tool approvals and privacy state update when returning to settings',
    (t) async {
      await showPage(t, size: const Size(390, 710));
      await tap(t, key('ai-manage-tools'));
      await tap(t, key('settings-tool-approvals'));
      await tap(t, key('tool-calculator'));
      await tap(t, key('tools-default'));
      expect(key('settings-revoke-tools'), findsOneWidget);
      await back(t);
      expect(find.textContaining('1 项已批准'), findsOneWidget);
      await tap(t, key('ai-privacy'));
      expect(find.byType(AiPrivacySettings), findsOneWidget);
      await tap(t, key('privacy-revoke-tools'));
      await tap(t, key('privacy-bookText'));
      await back(t);
      expect(find.textContaining('已批准'), findsNothing);
      expect(find.text('选文提问和翻译'), findsOneWidget);
    },
  );

  for (final (language, ink) in [('zh', true), ('en', false), ('ar', false)]) {
    testWidgets(
      'large type and long names keep the model editor usable in $language',
      (t) async {
        prefs.saveAiProviders([
          alice.copyWith(
            title: 'Long provider name for questions and translation',
            model: 'long-model-name-that-needs-multiple-lines-03',
          ),
          bob,
        ]);
        await prefs.saveDefaultImageModel((providerId: bob.id, model: 'image'));
        await showPage(
          t,
          size: const Size(320, 568),
          scale: 1.6,
          language: language,
          ink: ink,
        );
        for (final id in ['ai-chat-model', 'ai-image-model']) {
          await tap(t, key(id));
          await tap(t, key('ai-default-service'));
          await tap(t, key('ai-choice-B'));
          await t.enterText(key('ai-model-name'), 'new-draft');
          await back(t);
          expect(prefs.selectedAiService, alice.id);
          expect(t.takeException(), isNull);
        }
      },
    );
  }
  testWidgets(
    'search opens the actual control without changing the chosen service or privacy',
    (t) async {
      await showPage(
        t,
        size: const Size(350, 620),
        child: const Center(child: Text('Search')),
      );
      final before = prefs.aiPrivacy;
      final context = t.element(find.text('Search'));
      final l = L10n.of(context);
      final links = settingsIndex(context);
      for (final (query, target) in [
        ('默认对话模型', 'ai-chat-model'),
        (l.aiDefaultImageModel, 'ai-image-model'),
        ('默认批准的工具', 'settings-tool-approvals'),
        ('AI 高级设置', 'ai-advanced'),
        (l.settingsAiRpm, 'ai-rpm'),
        (l.settingsAiCache, 'ai-cache'),
        ('接口类型', 'ai-settings-protocol'),
        ('思考强度', 'ai-settings-effort'),
        ('阅读统计分析发送提醒', 'ai-reminder'),
      ]) {
        final hits = SettingLink.search(links, query, l);
        expect(hits, isNotEmpty, reason: query);
        final result = hits.first;
        final done = result.open(context);
        await t.pumpAndSettle();
        final match = key('setting-match-${result.anchor ?? result.title}');
        expect(match, findsOneWidget, reason: query);
        if (target != 'ai-advanced' && target != 'ai-settings-effort') {
          expect(key(target).hitTestable(), findsOneWidget, reason: query);
        } else if (target == 'ai-settings-effort') {
          expect(find.textContaining('当前模型不支持'), findsOneWidget);
        }
        expect(prefs.aiPrivacy, same(before));
        expect(prefs.selectedAiService, alice.id);
        await back(t);
        await done;
      }
    },
  );

  testWidgets(
    'discovery is explicit, filtered locally and never shared between providers',
    (t) async {
      final calls = <http.Request>[];
      await http.runWithClient(
        () async {
          await showPage(t);
          await tap(t, key('ai-chat-model'));
          expect(calls, isEmpty);
          await tap(t, key('ai-fetch-models'));
          expect(calls, hasLength(1));
          expect(calls.single.method, 'GET');
          expect(calls.single.url.host, 'alpha.invalid');
          expect(calls.single.body, isEmpty);
          expect(find.text('alpha-slow'), findsOneWidget);
          await t.enterText(key('ai-model-name'), 'FAST');
          await t.pumpAndSettle();
          expect(find.text('alpha-slow'), findsNothing);
          await tap(t, find.text('alpha-fast'));
          expect(prefs.getAiProviders().first['model'], alice.model);
          await tap(t, key('ai-default-service'));
          await tap(t, key('ai-choice-B'));
          expect(find.text('alpha-fast'), findsNothing);
          expect(
            t.widget<TextField>(key('ai-model-name')).controller!.text,
            bob.model,
          );
          await tap(t, key('ai-default-service'));
          await tap(t, key('ai-choice-A'));
          expect(
            t.widget<TextField>(key('ai-model-name')).controller!.text,
            'alpha-fast',
          );
          await tap(t, find.text('保存'));
          expect(calls, hasLength(1));
          expect(
            container
                .read(aiProvidersProvider.notifier)
                .getSelectedProvider()!
                .model,
            'alpha-fast',
          );
        },
        () => MockClient((request) async {
          calls.add(request);
          return http.Response(
            '{"data":[{"id":"alpha-fast"},{"id":"alpha-slow"}]}',
            200,
          );
        }),
      );
    },
  );

  testWidgets('a late provider response cannot change the other draft', (
    t,
  ) async {
    final reply = Completer<http.Response>();
    final calls = <http.Request>[];
    await http.runWithClient(
      () async {
        await showPage(t);
        await tap(t, key('ai-chat-model'));
        await t.tap(key('ai-fetch-models'));
        await t.pump();
        expect(calls, hasLength(1));
        await t.tap(key('ai-default-service'));
        await t.pump();
        await t.pump(const Duration(milliseconds: 420));
        await t.tap(key('ai-choice-B'));
        await t.pumpAndSettle();
        await t.enterText(key('ai-model-name'), 'only-beta');
        reply.complete(http.Response('{"data":[{"id":"stale-alpha"}]}', 200));
        await t.pumpAndSettle();
        expect(find.text('stale-alpha'), findsNothing);
        expect(
          t.widget<TextField>(key('ai-model-name')).controller!.text,
          'only-beta',
        );
        await tap(t, find.text('保存'));
        final registry = container.read(aiProvidersProvider.notifier);
        expect(registry.getSelectedProvider()!.model, 'only-beta');
        expect(registry.getProviderById(alice.id), alice);
        expect(calls.single.url.host, 'alpha.invalid');
      },
      () => MockClient((request) {
        calls.add(request);
        return reply.future;
      }),
    );
  });

  testWidgets(
    'a changed endpoint prevents discovery and cannot be overwritten by an old picker',
    (t) async {
      var sent = 0;
      await http.runWithClient(
        () async {
          await showPage(t);
          final registry = container.read(aiProvidersProvider.notifier);
          await tap(t, key('ai-chat-model'));
          registry.updateProvider(
            alice.copyWith(url: 'https://changed.invalid/v1/chat/completions'),
          );
          await t.pumpAndSettle();
          await tap(t, key('ai-fetch-models'));
          expect(sent, 0);
          await t.enterText(key('ai-model-name'), 'old-dialog');
          await tap(t, find.text('保存'));
          expect(
            registry.getSelectedProvider()!.url,
            contains('changed.invalid'),
          );
          expect(registry.getSelectedProvider()!.model, alice.model);
          expect(sent, 0);
        },
        () => MockClient((_) async {
          sent++;
          return http.Response('{}', 400);
        }),
      );
    },
  );
}
