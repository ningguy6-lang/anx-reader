import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/enums/ai_chat_display_mode.dart';
import 'package:anx_reader/enums/ai_panel_position.dart';
import 'package:anx_reader/enums/ai_prompts.dart';
import 'package:anx_reader/enums/ai_reasoning_effort.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/models/ai_provider.dart';
import 'package:anx_reader/page/settings_page/ai.dart';
import 'package:anx_reader/page/settings_page/ai_provider_detail_page.dart';
import 'package:anx_reader/page/settings_page/settings_page.dart';
import 'package:anx_reader/providers/ai_cache_count.dart';
import 'package:anx_reader/providers/ai_providers.dart';
import 'package:anx_reader/service/ai/privacy.dart';
import 'package:anx_reader/service/ai/tools/ai_tool_registry.dart';
import 'package:anx_reader/widgets/settings/setting_focus.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'ai_delivery_test.dart' show alice, bob;

class _CacheCount extends AiCacheCount {
  int _clears = 0;
  @override
  Future<int> build() async => 12;
  @override
  Future<void> clearCache() async {
    _clears++;
    state = const AsyncData(0);
  }
}

void main() {
  late ProviderContainer container;
  late _CacheCount cache;
  final prefs = Prefs();
  Finder control(String key) => find.byKey(ValueKey(key));

  setUp(() async {
    SharedPreferences.setMockInitialValues({'aiRpm': 0});
    await prefs.initPrefs();
    prefs.saveAiProviders([alice, bob]);
    prefs.selectedAiService = alice.id;
    cache = _CacheCount();
    container = ProviderContainer(
      overrides: [aiCacheCountProvider.overrideWith(() => cache)],
    );
    addTearDown(container.dispose);
  });

  Future<void> open(
    WidgetTester tester, {
    Size size = const Size(1024, 760),
    String? focus,
    double scale = 1,
    String language = 'zh',
  }) async {
    await tester.runAsync(() => L10n.delegate.load(Locale(language)));
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          locale: Locale(language),
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          theme: scale > 1 ? ThemeData.dark() : ThemeData.light(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
          home: Scaffold(
            body: SettingsPageBody(
              title: 'AI 设置',
              isMobile: false,
              sections: focus == null
                  ? const AISettings()
                  : SettingFocus(label: focus, child: const AISettings()),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> press(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  Future<void> back(WidgetTester tester) async {
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
  }

  testWidgets(
    'dashboard changes only the chosen account and model, format requires saving',
    (tester) async {
      await open(tester);
      final registry = container.read(aiProvidersProvider.notifier);
      expect(
        tester.getTopLeft(control('ai-manage-tools')).dx,
        tester.getTopLeft(control('ai-chat-model')).dx,
      );
      expect(
        tester.getTopLeft(control('ai-manage-tools')).dy,
        greaterThan(tester.getBottomLeft(control('ai-chat-model')).dy),
      );
      expect(control('ai-settings-protocol'), findsNothing);
      await press(tester, control('ai-chat-model'));
      await press(tester, control('ai-default-service'));
      await press(tester, control('ai-choice-B'));
      expect(registry.getSelectedProvider()?.id, alice.id);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'model-b',
      );
      await press(tester, find.text('保存'));
      expect(registry.getSelectedProvider()?.id, bob.id);
      expect(find.text('B · model-b'), findsOneWidget);
      await press(tester, control('ai-chat-model'));
      await tester.enterText(find.byType(TextField), 'other-model');
      await press(tester, find.text('保存'));
      expect(registry.getSelectedProvider()?.model, 'other-model');
      expect(registry.getProviderById(alice.id)?.model, alice.model);
      expect(prefs.defaultImageModel, isNull);
      await press(tester, control('ai-advanced'));
      await press(tester, control('ai-settings-protocol'));
      expect(find.text('Messages'), findsOneWidget);
      await press(tester, control('protocol-responses'));
      expect(find.byType(AiProviderDetailPage), findsOneWidget);
      expect(find.text('Responses'), findsOneWidget);
      await back(tester);
      expect(registry.getSelectedProvider()?.protocol, AiProtocol.openai);
      expect(find.text('Completions'), findsOneWidget);
    },
  );

  testWidgets(
    'reading panel preserves the split position when hidden, previews and updates type size',
    (tester) async {
      await open(tester, size: const Size(360, 620));
      await press(tester, control('ai-display'));
      await press(tester, control('ai-mode-split'));
      await press(tester, control('ai-position-bottom'));
      expect(prefs.aiPanelPosition, AiPanelPositionEnum.bottom);
      await press(tester, control('ai-mode-popup'));
      expect(prefs.aiChatDisplayMode, AiChatDisplayMode.popup);
      expect(control('ai-position-bottom'), findsNothing);
      await press(tester, control('ai-mode-adaptive'));
      expect(prefs.aiPanelPosition, AiPanelPositionEnum.bottom);
      tester.widget<Slider>(control('ai-font')).onChanged!(20);
      await tester.pumpAndSettle();
      await back(tester);
      expect(find.textContaining('20 pt'), findsOneWidget);
    },
  );

  testWidgets(
    'rate and cache changes commit on save and clearing has its own confirmation',
    (tester) async {
      await open(tester);
      await press(tester, control('ai-advanced'));
      await press(tester, control('ai-rpm'));
      await tester.enterText(control('ai-rpm-input'), '25');
      await press(tester, find.text('取消'));
      expect(prefs.aiRpm, 0);
      await press(tester, control('ai-rpm'));
      await tester.enterText(control('ai-rpm-input'), '');
      await press(tester, find.text('保存'));
      expect(control('ai-rpm-input'), findsOneWidget);
      await tester.enterText(control('ai-rpm-input'), '16');
      await press(tester, find.text('保存'));
      expect(prefs.aiRpm, 16);
      expect(find.text('每分钟最多 16 次'), findsOneWidget);
      await press(tester, control('ai-cache'));
      final l = L10n.of(tester.element(control('ai-cache-slider')));
      await press(tester, find.text(l.settingsAiCacheClear));
      await press(tester, find.text('取消').last);
      expect(cache._clears, 0);
      await press(tester, find.text(l.settingsAiCacheClear));
      await press(tester, find.text(l.settingsAiCacheClear).last);
      expect(cache._clears, 1);
      tester.widget<Slider>(control('ai-cache-slider')).onChanged!(230);
      await tester.pumpAndSettle();
      await press(tester, find.text('保存'));
      expect(prefs.maxAiCacheCount, 230);
      expect(find.text('最多保留 230 条'), findsOneWidget);
    },
  );

  testWidgets(
    'prompt editors distinguish customized templates from enabled shortcuts',
    (tester) async {
      await open(tester);
      await press(tester, control('ai-prompts'));
      for (final id in AiPrompts.values) {
        expect(control('ai-template-${id.name}'), findsOneWidget);
      }
      await press(tester, control('ai-template-summaryTheChapter'));
      await tester.enterText(control('selection-prompt-input'), '总结主要观点');
      await press(tester, find.text('保存'));
      expect(prefs.getAiPrompt(AiPrompts.summaryTheChapter), '总结主要观点');
      expect(find.text('已修改'), findsOneWidget);
      await press(tester, find.text('我的提示词'));
      await press(tester, control('ai-add-prompt'));
      await tester.enterText(control('ai-prompt-name'), '阅读提问');
      await tester.enterText(control('ai-prompt-content'), '本段的论据充分吗？');
      await press(tester, find.text('保存'));
      expect(prefs.userPrompts.single.enabled, isTrue);
      final row = control('ai-prompt-${prefs.userPrompts.single.id}');
      await press(
        tester,
        find.descendant(of: row, matching: find.byType(Switch)),
      );
      expect(prefs.userPrompts.single.enabled, isFalse);
      await back(tester);
      expect(find.textContaining('已启用 0 项'), findsOneWidget);
    },
  );

  testWidgets(
    'search focuses the requested template instead of the settings home',
    (tester) async {
      await open(tester, focus: '阅读统计分析', size: const Size(350, 540));
      expect(control('setting-match-阅读统计分析'), findsOneWidget);
      expect(control('ai-chat-model'), findsNothing);
      expect(
        control('ai-template-readingAnalysis').hitTestable(),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'setup validates keys, keeps edits when toggled and removes only the requested key',
    (tester) async {
      prefs.saveAiProviders([alice.copyWith(isBuiltin: true, apiKeys: [])]);
      await open(tester);
      final registry = container.read(aiProvidersProvider.notifier);
      expect(control('ai-test-service'), findsNothing);
      await press(tester, control('ai-setup-service'));
      final input = find.byWidgetPredicate(
        (widget) =>
            widget is TextField && widget.decoration?.labelText == 'API Key',
      );
      for (final value in ['first', 'second']) {
        await press(tester, control('ai-add-key'));
        await press(tester, find.text('确认'));
        expect(find.byType(AlertDialog), findsOneWidget);
        await tester.enterText(input.last, value);
        await press(tester, find.text('确认'));
      }
      await tester.enterText(input.last, 'edited');
      await press(tester, find.byType(Switch).last);
      await press(tester, find.byType(Switch).last);
      await press(tester, find.byTooltip('删除').first);
      await press(tester, find.text('删除'));
      expect(tester.widget<TextField>(input).controller?.text, 'edited');
      expect(registry.getSelectedProvider()?.hasValidKey, isFalse);
      await press(tester, find.text('保存'));
      expect(registry.getSelectedProvider()?.currentApiKey, 'edited');
      expect(control('ai-setup-service'), findsNothing);
      await press(tester, control('ai-advanced'));
      expect(control('ai-test-service'), findsOneWidget);
    },
  );

  testWidgets(
    'disabling the current account waits for an explicit choice, no silent fallback',
    (tester) async {
      await open(tester);
      final registry = container.read(aiProvidersProvider.notifier);
      await press(tester, control('ai-manage-providers'));
      await press(
        tester,
        find.descendant(
          of: control('ai-provider-A'),
          matching: find.byType(Switch),
        ),
      );
      await back(tester);
      expect(registry.getSelectedProvider(), isNull);
      expect(control('ai-test-service'), findsNothing);
      await press(tester, control('ai-chat-model'));
      expect(control('ai-choice-A'), findsNothing);
      await press(tester, control('ai-choice-B'));
      expect(registry.getSelectedProvider(), isNull);
      await press(tester, find.text('保存'));
      expect(registry.getSelectedProvider()?.id, bob.id);
    },
  );

  testWidgets('effort follows its model and disappears when unavailable', (
    tester,
  ) async {
    prefs.saveAiProviders([
      alice.copyWith(
        url: 'https://api.openai.com/v1/chat/completions',
        model: 'gpt-6.3-astra',
      ),
    ]);
    await open(tester);
    final registry = container.read(aiProvidersProvider.notifier);
    await press(tester, control('ai-advanced'));
    await press(tester, control('ai-settings-effort'));
    await press(tester, control('effort-high'));
    expect(
      registry.getSelectedProvider()?.reasoningEffort,
      AiReasoningEffort.high,
    );
    for (final model in ['gpt-4o-mini', 'gpt-6.3-astra']) {
      await back(tester);
      await press(tester, control('ai-chat-model'));
      await tester.enterText(find.byType(TextField), model);
      await press(tester, find.text('保存'));
      await press(tester, control('ai-advanced'));
      if (model == 'gpt-4o-mini') {
        expect(control('ai-settings-effort'), findsNothing);
      } else {
        expect(
          find.descendant(
            of: control('ai-settings-effort'),
            matching: find.text('高'),
          ),
          findsOneWidget,
        );
      }
    }
  });

  testWidgets(
    'locked tools open privacy settings while ordinary switches affect availability',
    (tester) async {
      await prefs.saveAiPrivacy({});
      await open(tester);
      await press(tester, control('ai-manage-tools'));
      await press(tester, control('ai-tool-calculator'));
      expect(prefs.enabledAiToolIds, isNot(contains('calculator')));
      final notes = control('ai-tool-notes_search');
      expect(
        find.descendant(
          of: notes,
          matching: find.byIcon(Icons.lock_outline_rounded),
        ),
        findsOneWidget,
      );
      await press(tester, notes);
      expect(find.text('AI 隐私'), findsWidgets);
      await back(tester);
      expect(prefs.availableAiToolIds, isNot(contains('notes_search')));
      expect(prefs.enabledAiToolIds, contains('notes_search'));
      expect(prefs.hasToolApprovals, isFalse);
    },
  );

  testWidgets('chapter lock shows both uses and moves to each exact switch', (
    tester,
  ) async {
    await prefs.saveAiPrivacy(AiData.library.toSet());
    await open(tester, size: const Size(350, 620));
    await press(tester, control('ai-manage-tools'));
    final chapter = control('ai-tool-current_chapter_content');
    for (final label in ['章节、目录、书内搜索和阅读报告', '进度、阅读时长、历史和统计分析']) {
      expect(
        find.descendant(of: chapter, matching: find.textContaining(label)),
        findsOneWidget,
      );
    }
    await press(tester, chapter);
    expect(find.textContaining('还缺 2 项'), findsOneWidget);
    for (final use in ['chapters', 'activity']) {
      final target = control('privacy-use-$use');
      expect(
        target.hitTestable(),
        findsOneWidget,
        reason: 'automatic jump to $use',
      );
      expect(
        find.ancestor(
          of: target,
          matching: find.byWidgetPredicate(
            (w) => w.key.toString().contains('setting-match-'),
          ),
        ),
        findsOneWidget,
      );
      await tester.tap(target);
      await tester.pumpAndSettle();
      if (use == 'chapters') {
        expect(prefs.availableAiToolIds, contains('book_content_search'));
        expect(
          prefs.availableAiToolIds,
          isNot(contains('current_chapter_content')),
        );
        expect(find.textContaining('还缺 1 项'), findsOneWidget);
      }
    }
    await press(tester, control('privacy-tool-return'));
    expect(
      find.descendant(of: chapter, matching: find.byType(Switch)),
      findsOneWidget,
    );
    expect(prefs.availableAiToolIds, contains('current_chapter_content'));
    expect(prefs.aiPrivacy.rule(AiData.bookText).uses, {AiExtra.chapters});
    expect(prefs.aiPrivacy.rule(AiData.readingInfo).uses, {AiExtra.activity});
    expect(prefs.hasToolApprovals, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('locked lists explain scope and point to the right book list', (
    tester,
  ) async {
    await prefs.saveAllAiSwitches(true);
    await prefs.saveAiBookRule(
      AiData.readingInfo,
      AiBookRule(onlyListed: true, uses: {AiExtra.activity}),
    );
    await open(tester);
    await press(tester, control('ai-manage-tools'));
    final history = control('ai-tool-reading_history');
    expect(
      find.descendant(of: history, matching: find.textContaining('名单为空')),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: control('ai-tool-tags_list'),
        matching: find.textContaining('整库'),
      ),
      findsOneWidget,
    );
    await press(tester, history);
    expect(control('privacy-rules-readingInfo').hitTestable(), findsOneWidget);
    expect(control('setting-match-阅读信息的图书名单'), findsOneWidget);
    expect(prefs.aiPrivacy.rule(AiData.readingInfo).empty, isTrue);
    expect(prefs.hasToolApprovals, isFalse);
  });

  for (final language in ['zh', 'en']) {
    testWidgets(
      'narrow settings, large text and dark theme keep all controls usable ($language)',
      (tester) async {
        prefs.saveAiProviders([
          alice.copyWith(
            title: 'Very long provider name for reading',
            model: 'long-custom-id-for-book-summaries-v1',
          ),
          bob,
        ]);
        await open(
          tester,
          size: const Size(320, 580),
          scale: 1.8,
          language: language,
        );
        expect(tester.takeException(), isNull);
        for (final key in [
          'ai-manage-tools',
          'ai-display',
          'ai-prompts',
          'ai-advanced',
          'ai-manage-providers',
        ]) {
          expect(control(key), findsOneWidget, reason: key);
          await press(tester, control(key));
          if (key == 'ai-advanced') {
            await press(tester, control('ai-edit-service'));
            expect(find.byType(AiProviderDetailPage), findsOneWidget);
            await back(tester);
          }
          if (key == 'ai-manage-tools') {
            for (final tool in AiToolRegistry.definitions) {
              expect(control('ai-tool-${tool.id}'), findsOneWidget);
            }
          }
          expect(tester.takeException(), isNull, reason: key);
          await back(tester);
        }
      },
    );
  }
}
