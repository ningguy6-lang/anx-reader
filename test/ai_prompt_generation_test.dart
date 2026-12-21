import 'dart:async';
import 'dart:convert';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/enums/ai_prompts.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/page/settings_page/ai/prompts.dart';
import 'package:anx_reader/service/ai/model_gateway.dart';
import 'package:anx_reader/service/ai/privacy.dart';
import 'package:anx_reader/service/ai/prompt_draft.dart';
import 'package:anx_reader/service/ai/prompt_generate.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:langchain_core/chat_models.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'ai_delivery_test.dart' show alice, bob, answer;

void main() {
  final prefs = Prefs();
  const chapter = AiPrompts.summaryTheChapter;
  const original = 'private saved instruction';
  const draft = '梳理本章的三条主线，并用一句话概括转折。';
  const effect = '只列三点，每点一句。\n不剧透后文。';

  setUp(() async {
    SharedPreferences.setMockInitialValues({'aiRpm': 0});
    await prefs.initPrefs();
    prefs.saveAiProviders([alice, bob]);
    prefs.selectedAiService = alice.id;
    await prefs.saveAiPrompt(chapter, original);
  });

  test(
    'v2 book grants survive upgrade and cannot authorize generating prompts',
    () async {
      final legacy = AiPrivacy.fromPreference([
        jsonEncode({
          'version': 2,
          'enabled': ['notes'],
          'rules': {
            for (final data in AiData.library)
              data.name: AiBookRule(onlyListed: data == AiData.notes).toJson(),
          },
        }),
      ]);
      expect(legacy.allowed, {AiData.notes});
      expect(legacy.rule(AiData.notes).onlyListed, isTrue);
      expect(legacy.canGeneratePrompt, isFalse);
      var sent = 0;
      await http.runWithClient(
        () async {
          await prefs.saveAiPrivacy(AiData.library.toSet());
          await expectLater(
            PromptDraft(
              alice,
              active: () => true,
            ).generate(chapter, requirements: effect, chinese: true),
            throwsA(isA<AiPrivacyDenied>()),
          );
        },
        () => MockClient((request) async {
          sent++;
          return answer(draft);
        }),
      );
      expect(sent, 0);
      expect(await prefs.savePromptGeneration(true), isTrue);
      await prefs.initPrefs();
      expect(prefs.aiPrivacy.canGeneratePrompt, isTrue);
      expect(
        (await prefs.buildPrefsBackupMap()).containsKey('aiPrivacy'),
        isFalse,
      );
      expect(await prefs.savePromptGeneration(false), isTrue);
      expect(prefs.aiPrivacy.allowed, AiData.library.toSet());
    },
  );

  test(
    'old fixed-template permission does not cover typed requirements',
    () async {
      final prior = const AiPrivacy.none()
          .withAccess({AiData.notes, AiData.promptTemplate})
          .withRule(
            AiData.notes,
            AiBookRule(onlyListed: true, uses: {AiExtra.quotes}),
          );
      final stored = jsonDecode(prior.toPreference().single);
      stored['rules']['promptTemplate']['uses'] = ['generatePrompt'];
      await prefs.prefs.setStringList('aiPrivacy', [jsonEncode(stored)]);
      await prefs.initPrefs();
      expect(prefs.aiPrivacy.allowed, {AiData.notes});
      expect(prefs.aiPrivacy.rule(AiData.notes).onlyListed, isTrue);
      expect(prefs.aiPrivacy.rule(AiData.notes).uses, {AiExtra.quotes});
      expect(prefs.aiPrivacy.canGeneratePrompt, isFalse);
      var sent = 0;
      await http.runWithClient(
        () async {
          await expectLater(
            PromptDraft(
              alice,
              active: () => true,
            ).generate(chapter, requirements: effect, chinese: true),
            throwsA(isA<AiPrivacyDenied>()),
          );
          await prefs.savePromptGeneration(true);
          for (final invalid in [
            '   \n',
            'x' * (PromptDraft.maxRequirements + 1),
          ]) {
            await expectLater(
              PromptDraft(
                alice,
                active: () => true,
              ).generate(chapter, requirements: invalid, chinese: true),
              throwsFormatException,
            );
          }
        },
        () => MockClient((_) async {
          sent++;
          return answer(draft);
        }),
      );
      expect(sent, 0);
    },
  );

  test('revoking and regranting while queued cancels the original request before POST', () async {
    await prefs.savePromptGeneration(true);
    var sent = 0;
    final waiting = Completer<void>();
    final resume = Completer<void>();
    final limiter = CallWindow(
      sleep: (_) {
        waiting.complete();
        return resume.future;
      },
    );
    await limiter.reserve(1, () => true);
    final job = ReadingJob(
      alice,
      grants: const {ReadingGrant.promptTemplate},
      active: () => true,
      limiter: limiter,
      rpm: 1,
    );
    job.prepare([
      ChatMessage.humanText('template'),
    ], ReadingGrant.promptTemplate);
    final client = ModelHttpClient(
      job,
      transport: MockClient((_) async {
        sent++;
        return answer(draft);
      }),
    );
    addTearDown(client.close);
    final rejected = expectLater(
      client.post(Uri.parse(alice.url), body: 'template'),
      throwsA(isA<AiPrivacyDenied>()),
    );
    await waiting.future;
    await prefs.savePromptGeneration(false);
    await prefs.savePromptGeneration(true);
    resume.complete();
    await rejected;
    expect(sent, 0);
  });

  test('each task sends only its contract and the requested effect and restores missing slots', () async {
    await prefs.savePromptGeneration(true);
    expect(prefs.aiPrivacy.allowed, {AiData.promptTemplate});
    final tasks = <String>{};
    await http.runWithClient(
      () async {
        for (final task in AiPrompts.values) {
          final value = await PromptDraft(
            alice,
            active: () => true,
          ).generate(task, requirements: '  $effect  ', chinese: true);
          expect(value, contains(draft));
          expect(value, isNot(contains('unpublished reasoning')));
          for (final slot in task.slots) {
            expect('{{$slot}}'.allMatches(value), hasLength(1));
          }
          if (task == AiPrompts.mindmap) {
            expect(value, contains('mindmap_draw'));
            expect(value, contains('hierarchicalList'));
          }
          if (task == AiPrompts.summaryThePreviousContent) {
            await prefs.saveAiPrompt(task, value);
            expect(
              generatePromptSummaryThePreviousContent('my earlier text')
                  .buildString(),
              contains('my earlier text'),
            );
          }
          if (task == AiPrompts.translate) {
            await prefs.saveAiPrompt(task, value);
            final rendered = generatePromptTranslate(
              'my passage',
              'zh',
              'en',
              contextText: 'my reference',
            ).buildString();
            expect(rendered, contains('my passage'));
            expect(rendered, contains('my reference'));
          }
        }
      },
      () => MockClient((req) async {
        expect(req.url.toString(), alice.url);
        final body = utf8.decode(req.bodyBytes);
        for (final hidden in [
          original,
          'my passage',
          'my reference',
          'my earlier text',
          'a-key',
          'b-key',
        ]) {
          expect(body, isNot(contains(hidden)));
        }
        final data = jsonDecode(body);
        expect(data['tools'], isNull);
        expect(data['model'], alice.model);
        expect(data['messages'], hasLength(2));
        expect(data['messages'].last['role'], 'user');
        expect(data['messages'].last['content'], effect);
        final system = data['messages'].first['content'] as String;
        expect(system, isNot(contains(effect)));
        tasks.add(system);
        return answer('<think>unpublished reasoning</think>$draft');
      }),
    );
    expect(tasks, hasLength(8));
    expect(prefs.getAiPrompt(chapter), original);
  });

  test('unusable answers cannot create a broken template', () {
    for (final value in [
      '{{book}}',
      '{wrong}',
      'bad {{',
      '<think>no output</think>',
      'a' * 4001,
    ]) {
      expect(
        () => PromptDraft.normalize(chapter, value, chinese: true),
        throwsFormatException,
      );
    }
    expect(
      PromptDraft.normalize(
        AiPrompts.test,
        'Greet in {language_locale}',
        chinese: false,
      ),
      'Greet in {{language_locale}}',
    );
  });

  Finder key(String id) => find.byKey(ValueKey(id));
  final input = key('selection-prompt-input');
  final generate = key('ai-generate-summaryTheChapter');
  final requirements = key('prompt-requirements');
  final submit = key('generate-prompt-draft');
  String text(WidgetTester t) => t.widget<TextField>(input).controller!.text;
  String request(WidgetTester t) =>
      t.widget<TextField>(requirements).controller!.text;
  Future<void> mount(WidgetTester t) async {
    await t.pumpWidget(
      const ProviderScope(
        child: MaterialApp(
          locale: Locale('zh'),
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: Scaffold(body: AiTemplatesPane()),
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  Future<void> tap(WidgetTester t, Finder target) async {
    await t.ensureVisible(target);
    await t.pumpAndSettle();
    await t.tap(target);
    await t.pumpAndSettle();
  }

  Future<void> flush(WidgetTester t) async {
    for (var i = 0; i < 6; i++) {
      await t.pump(const Duration(milliseconds: 70));
      await t.runAsync(() => Future<void>.delayed(Duration.zero));
    }
  }

  Future<void> generateDraft(WidgetTester t, [String? intent]) async {
    if (intent != null) await t.enterText(requirements, intent);
    await t.pumpAndSettle();
    await t.ensureVisible(submit);
    await t.pumpAndSettle();
    await t.tap(submit);
    await flush(t);
  }

  testWidgets(
    'user describes the effect before sending and can revise, undo, cancel or save',
    (t) async {
      final sent = <String>[];
      const second = '只要一句话，像给小朋友讲故事。';
      const revised = '用讲故事的语气，给小朋友写一句话。';
      await http.runWithClient(
        () async {
          await mount(t);
          for (final task in AiPrompts.values) {
            expect(key('ai-generate-${task.name}'), findsOneWidget);
          }
          await tap(t, key('privacy-promptTemplate'));
          await tap(t, generate);
          expect(input, findsNothing);
          expect(request(t), isEmpty);
          expect(
            t.widget<TextField>(requirements).decoration!.hintText,
            contains('人物'),
          );
          expect(t.widget<ButtonStyleButton>(submit).enabled, isFalse);
          await t.enterText(requirements, '   \n');
          await t.pump();
          expect(t.widget<ButtonStyleButton>(submit).enabled, isFalse);
          await t.enterText(requirements, effect);
          await t.pumpAndSettle();
          expect(sent, isEmpty);
          await generateDraft(t);
          expect(sent, [effect]);
          expect(text(t), draft);
          expect(prefs.getAiPrompt(chapter), original);
          await tap(t, key('describe-prompt'));
          expect(request(t), effect);
          await generateDraft(t, second);
          expect(text(t), revised);
          expect(sent, [effect, second]);
          await tap(t, key('undo-prompt-generation'));
          expect(text(t), draft);
          await tap(t, find.text('取消'));
          expect(prefs.getAiPrompt(chapter), original);
          await tap(t, generate);
          expect(request(t), isEmpty);
          await generateDraft(t, effect);
          await t.enterText(input, '$draft 已编辑');
          await tap(t, find.text('保存'));
          expect(prefs.getAiPrompt(chapter), '$draft 已编辑');
          expect(sent, [effect, second, effect]);
          expect(
            (await prefs.buildPrefsBackupMap()).toString(),
            isNot(contains(second)),
          );
        },
        () => MockClient((req) async {
          final body = jsonDecode(utf8.decode(req.bodyBytes));
          expect(body.toString(), isNot(contains(original)));
          expect(body.toString(), isNot(contains(draft)));
          sent.add(body['messages'].last['content'] as String);
          return answer(sent.last == second ? revised : draft);
        }),
      );
    },
  );

  testWidgets('no grant, missing key and manual editing do not dispatch', (
    t,
  ) async {
    var sent = 0;
    await http.runWithClient(
      () async {
        await mount(t);
        await tap(t, generate);
        await t.enterText(requirements, effect);
        await t.pumpAndSettle();
        expect(t.widget<ButtonStyleButton>(submit).enabled, isFalse);
        await tap(
          t,
          find.descendant(
            of: find.byType(AlertDialog),
            matching: key('privacy-promptTemplate'),
          ),
        );
        expect(t.widget<ButtonStyleButton>(submit).enabled, isTrue);
        await tap(t, find.text('取消'));
        await tap(t, find.text('总结本章内容'));
        expect(text(t), original);
        expect(requirements, findsNothing);
        await tap(t, find.text('取消'));
        await t.pumpWidget(const SizedBox());
        prefs.saveAiProviders([alice.copyWith(apiKeys: [])]);
        await mount(t);
        await tap(t, generate);
        expect(key('prompt-configure-model'), findsOneWidget);
        await t.enterText(requirements, effect);
        await t.pump();
        expect(t.widget<ButtonStyleButton>(submit).enabled, isFalse);
        expect(sent, 0);
      },
      () => MockClient((_) async {
        sent++;
        return answer(draft);
      }),
    );
  });

  testWidgets(
    'a broken response preserves the edited draft and allows a retry at phone size',
    (t) async {
      await t.binding.setSurfaceSize(const Size(320, 580));
      addTearDown(() => t.binding.setSurfaceSize(null));
      await prefs.savePromptGeneration(true);
      var calls = 0;
      await http.runWithClient(
        () async {
          await mount(t);
          await tap(t, find.text('总结本章内容'));
          await t.enterText(input, 'unsaved work');
          await tap(t, key('describe-prompt'));
          await t.enterText(requirements, effect);
          await tap(t, find.text('返回编辑'));
          expect(text(t), 'unsaved work');
          expect(calls, 0);
          await tap(t, key('describe-prompt'));
          expect(request(t), effect);
          await generateDraft(t);
          expect(request(t), effect);
          expect(prefs.getAiPrompt(chapter), original);
          expect(calls, 1);
          expect(
            find.text(L10n.of(t.element(requirements)).aiInvalidReply),
            findsOneWidget,
          );
          await generateDraft(t);
          expect(text(t), draft);
          expect(calls, 2);
          await tap(t, key('undo-prompt-generation'));
          expect(text(t), 'unsaved work');
          await tap(t, find.text('取消'));
          expect(prefs.getAiPrompt(chapter), original);
          expect(t.takeException(), isNull);
        },
        () => MockClient((req) async {
          expect(utf8.decode(req.bodyBytes), isNot(contains('unsaved work')));
          return answer(++calls == 1 ? '{{no_such_variable}}' : draft);
        }),
      );
    },
  );

  for (final change in ['stop', 'revoke', 'switch', 'close']) {
    testWidgets('late result ignored on $change', (t) async {
      await prefs.savePromptGeneration(true);
      final pending = Completer<http.Response>();
      var calls = 0;
      await http.runWithClient(
        () async {
          await mount(t);
          await tap(t, generate);
          await generateDraft(t, effect);
          expect(calls, 1);
          switch (change) {
            case 'stop':
              await t.tap(key('stop-prompt-generation'));
            case 'revoke':
              await prefs.savePromptGeneration(false);
            case 'switch':
              prefs.selectedAiService = bob.id;
            case 'close':
              await t.tap(find.text('取消'));
          }
          pending.complete(answer(draft));
          await flush(t);
          await t.pumpAndSettle();
          expect(prefs.getAiPrompt(chapter), original);
          if (change != 'close') expect(request(t), effect);
          expect(input, findsNothing);
          expect(calls, 1);
        },
        () => MockClient((_) {
          calls++;
          return pending.future;
        }),
      );
    });
  }
}
