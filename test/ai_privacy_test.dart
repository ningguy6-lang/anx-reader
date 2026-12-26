import 'dart:async';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/enums/lang_list.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/models/book.dart';
import 'package:anx_reader/models/book_note.dart';
import 'package:anx_reader/page/search/settings_index.dart';
import 'package:anx_reader/page/settings_page/ai_privacy.dart';
import 'package:anx_reader/page/settings_page/settings_area.dart';
import 'package:anx_reader/service/ai/model_gateway.dart';
import 'package:anx_reader/service/ai/privacy.dart';
import 'package:anx_reader/service/ai/prompt_generate.dart';
import 'package:anx_reader/service/ai/tools/ai_tool_registry.dart';
import 'package:anx_reader/service/ai/tools/repository/books_repository.dart';
import 'package:anx_reader/service/ai/tools/repository/notes_repository.dart';
import 'package:anx_reader/service/translate/selection_translation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:langchain_core/chat_models.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'ai_delivery_test.dart' show alice;
import 'ai_permissions.dart';

class _RejectWrites extends Fake implements SharedPreferences {
  @override
  Future<bool> setStringList(String key, List<String> value) async => false;

  @override
  Future<void> reload() async {}
}

void main() {
  final prefs = Prefs();
  final denied = throwsA(isA<AiPrivacyDenied>());
  final messages = [ChatMessage.humanText('private text')];

  setUpAll(() async {
    for (final language in ['zh', 'en']) {
      await L10n.delegate.load(Locale(language));
    }
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await prefs.initPrefs();
  });

  ReadingJob job(
    Iterable<ReadingGrant> grants, {
    List<String> tools = const [],
    String? bookKey,
    CallWindow? limiter,
  }) => ReadingJob(
    alice,
    grants: grants,
    bookKey: bookKey,
    active: () => true,
    maxCalls: 3,
    tools: tools,
    rpm: 1,
    limiter: limiter ?? CallWindow(),
  );

  test('device opt-in starts closed, survives restart and ignores imported permissions', () async {
    expect(prefs.aiPrivacy.allowed, isEmpty);
    expect(AiPrivacy.fromPreference('bookText').allowed, isEmpty);
    expect(AiPrivacy.fromPreference(['notes', 'unknown']).allowed, isEmpty);
    expect(await prefs.saveAiPrivacy({AiData.notes}), isTrue);
    await prefs.initPrefs();
    expect(prefs.aiPrivacy.allowed, {AiData.notes});
    expect(await prefs.buildPrefsBackupMap(), isNot(contains('aiPrivacy')));
    await prefs.applyPrefsBackupMap({
      'aiPrivacy': {
        'type': 'stringList',
        'value': ['bookText', 'readingInfo'],
      },
    });
    await prefs.initPrefs();
    expect(prefs.aiPrivacy.allowed, {AiData.notes});
  });

  test('failed writes keep revocations and never grant new access', () async {
    await prefs.saveAiPrivacy({AiData.bookText});
    final original = prefs.prefs;
    addTearDown(() => prefs.prefs = original);
    prefs.prefs = _RejectWrites();
    final saving = prefs.saveAiPrivacy({AiData.notes});
    expect(prefs.aiPrivacy.allowed, isEmpty);
    expect(await saving, isFalse);
    expect(prefs.aiPrivacy.allowed, isEmpty);
    expect(prefs.savingPrivacy, isFalse);
  });

  test('every tool is classified and old or one-off approvals cannot override privacy', () async {
    expect(
      AiToolRegistry.defaultEnabledToolIds(),
      unorderedEquals(AiPrivacy.toolRequirements.keys),
    );
    expect(prefs.availableAiToolIds, [
      'calculator',
      'current_time',
      'mindmap_draw',
    ]);
    expect(prefs.aiPrivacy.allowsTool('new_tool'), isFalse);
    expect(await prefs.saveChatTools(alice, ['notes_search']), isFalse);
    await prefs.saveAiPrivacy(AiData.values.toSet());
    await allowUses({AiExtra.activity, AiExtra.chapters});
    expect(
      await prefs.saveChatTools(alice, [
        'calculator',
        'notes_search',
        'current_book_toc',
        'reading_history',
      ]),
      isTrue,
    );
    await prefs.saveAiPrivacy({AiData.readingInfo});
    expect(prefs.approvedChatTools(alice), ['calculator', 'reading_history']);
    for (final tool in ['current_book_toc', 'notes_search']) {
      final stale = job(
        [ReadingGrant.input, ReadingGrant.tools],
        tools: [tool],
      );
      expect(() => stale.prepare(messages, ReadingGrant.tools), denied);
    }
    await prefs.saveAiPrivacy({});
    expect(prefs.approvedChatTools(alice), ['calculator']);
    final safe = job(
      [ReadingGrant.input, ReadingGrant.tools],
      tools: ['calculator'],
    );
    await safe.before(messages, ReadingGrant.tools);
    expect(safe.calls, 1);
  });

  test(
    'locked tools list only missing switches and applicable list limits',
    () async {
      const chapter = 'current_chapter_content';
      const empty = AiPrivacy.none();
      expect(empty.toolBlocks(chapter).map((b) => b.extra ?? b.data), [
        AiData.bookText,
        AiExtra.chapters,
        AiData.readingInfo,
        AiExtra.activity,
      ]);
      final basic = empty.withAccess(AiData.library);
      for (final tool in [
        'current_book_toc',
        chapter,
        'chapter_content_by_href',
      ]) {
        expect(basic.toolBlocks(tool).map((b) => b.extra), [
          AiExtra.chapters,
          AiExtra.activity,
        ]);
      }
      expect(
        basic.toolBlocks('book_content_search').single.extra,
        AiExtra.chapters,
      );
      for (final tool in ['current_reading_metadata', 'reading_history']) {
        expect(basic.toolBlocks(tool).single.extra, AiExtra.activity);
      }
      expect(basic.toolBlocks('notes_search'), isEmpty);
      expect(basic.toolBlocks('bookshelf_lookup'), isEmpty);
      final all = basic.withAllSwitches(true);
      expect(
        AiToolRegistry.defaultEnabledToolIds().every(all.allowsTool),
        isTrue,
      );
      final a = privacyBookKey(1, DateTime(2026));
      final b = privacyBookKey(2, DateTime(2026));
      const info = AiData.readingInfo;
      const text = AiData.bookText;
      final limited = all.withRule(
        info,
        all.rule(info).change(onlyListed: true),
      );
      expect(
        limited.toolBlocks('reading_history').single.list,
        AiListBlock.empty,
      );
      expect(
        limited.toolBlocks('tags_list').single.list,
        AiListBlock.wholeLibrary,
      );
      final one = limited.withRule(
        info,
        limited.rule(info).assign(a, AiBookChoice.whitelist),
      );
      expect(one.allowsTool(chapter), isTrue);
      final disjoint = one.withRule(
        text,
        one.rule(text).assign(a, AiBookChoice.blacklist),
      );
      expect(
        disjoint.toolBlocks(chapter).single.list,
        AiListBlock.noSharedBook,
      );
      expect(disjoint.allowsTool(chapter), isFalse);
      expect(
        disjoint
            .withRule(info, one.rule(info).assign(b, AiBookChoice.whitelist))
            .allowsTool(chapter),
        isTrue,
      );
    },
  );

  test(
    'failed bulk opt-in cannot leave latent uses or revive cancelled jobs',
    () async {
      await prefs.saveAiPrivacy({AiData.bookText});
      final pending = job([ReadingGrant.selection]);
      final original = prefs.prefs;
      addTearDown(() => prefs.prefs = original);
      prefs.prefs = _RejectWrites();
      expect(await prefs.saveAllAiSwitches(true), isFalse);
      expect(prefs.aiPrivacy.allowed, isEmpty);
      expect(prefs.aiPrivacy.canGeneratePrompt, isFalse);
      for (final data in AiData.values) {
        expect(prefs.aiPrivacy.rule(data).uses, isEmpty);
      }
      prefs.prefs = original;
      await prefs.saveAiPrivacy({AiData.bookText});
      expect(prefs.aiPrivacy.available(AiData.bookText, AiExtra.pdf), isFalse);
      await prefs.saveAllAiSwitches(true);
      expect(() => pending.prepare(messages, ReadingGrant.selection), denied);
      expect(pending.calls, 0);
    },
  );

  test('web, voice, translations, prompts and reports check every attached data type', () async {
    for (final grant in [
      ReadingGrant.selection,
      ReadingGrant.visible,
      ReadingGrant.ahead,
      ReadingGrant.context,
      ReadingGrant.examples,
      ReadingGrant.chapter,
      ReadingGrant.book,
      ReadingGrant.notes,
      ReadingGrant.statistics,
      ReadingGrant.bookInfo,
    ]) {
      final mixed = job([grant, ReadingGrant.web, ReadingGrant.voice]);
      expect(() => mixed.prepare(messages, ReadingGrant.web), denied);
      expect(() => mixed.prepare(messages, ReadingGrant.voice), denied);
      expect(mixed.calls, 0);
    }
    for (final prompt in [
      generatePromptTranslate('text', 'en', 'zh'),
      generatePromptFullTextTranslate('text', 'en', 'zh'),
      generatePromptSummaryThePreviousContent('text'),
    ]) {
      expect(prompt.grant.data, AiData.bookText);
    }
    expect(generatePromptTest().grant, ReadingGrant.input);
    await job([ReadingGrant.input]).before(messages, ReadingGrant.input);
    final local = job([ReadingGrant.localReportNotes]);
    local.require(ReadingGrant.localReportNotes);
    expect(
      () => local.prepare(messages, ReadingGrant.localReportNotes),
      throwsStateError,
    );
  });

  test('revoke while queued at the HTTP client blocks the POST even after enabling again', () async {
    await prefs.saveAiPrivacy({AiData.bookText});
    final paused = Completer<void>(), resume = Completer<void>();
    final window = CallWindow(
      sleep: (_) {
        paused.complete();
        return resume.future;
      },
    );
    await window.reserve(1, () => true);
    final pending = job([ReadingGrant.selection], limiter: window);
    pending.prepare(messages, ReadingGrant.selection);
    int sent = 0;
    final client = ModelHttpClient(
      pending,
      transport: MockClient((_) async {
        sent++;
        return http.Response('', 200);
      }),
    );
    addTearDown(client.close);
    final result = client.post(Uri.parse(alice.url), body: 'private text');
    await paused.future;
    final saving = prefs.saveAiPrivacy({});
    expect(pending.current, isFalse);
    await saving;
    await prefs.saveAiPrivacy({AiData.bookText});
    resume.complete();
    await expectLater(result, denied);
    expect(sent, 0);
    expect(job([ReadingGrant.selection]).current, isTrue);
  });

  test(
    'revoking optional note fields blocks the follow-up with old tool results',
    () async {
      await prefs.saveAiPrivacy(AiData.values.toSet());
      await allowUses({AiExtra.activity, AiExtra.quotes});
      final agent = job([ReadingGrant.tools], tools: ['notes_search']);
      await agent.before(messages, ReadingGrant.tools);
      final unaffected = job([ReadingGrant.statistics]);
      await prefs.saveAiPrivacy({AiData.notes, AiData.readingInfo});
      expect(() => agent.prepare(messages, ReadingGrant.tools), denied);
      expect(agent.calls, 1);
      expect(unaffected.current, isTrue);
    },
  );

  test('reading info alone omits descriptions and raw positions', () async {
    final result = BookSearchResult(
      Book.mock().copyWith(
        description: 'private description',
        lastReadPosition: 'private chapter',
      ),
    );
    expect(() => result.toMap(prefs.aiPrivacy), denied);
    await prefs.saveAiPrivacy({AiData.readingInfo});
    final info = result.toMap(prefs.aiPrivacy);
    expect(info['title'], result.book.title);
    expect(info.containsKey('description'), isFalse);
    expect(info.containsKey('lastReadPosition'), isFalse);
    final pending = job([ReadingGrant.tools], tools: ['bookshelf_lookup']);
    await prefs.saveAiPrivacy({AiData.readingInfo, AiData.bookText});
    await allowUses({AiExtra.chapters});
    final withText = result.toMap(prefs.aiPrivacy);
    expect(withText['description'], 'private description');
    expect(result.toMap(pending.privacy), info);
  });

  test('note access alone returns only the user note, never a snippet or reading metadata', () async {
    final result = NoteSearchResult(
      book: Book.mock().copyWith(title: 'private book'),
      note: BookNote(
        bookId: 1,
        readerNote: 'my note',
        content: 'private quote',
        cfi: 'private position',
        chapter: 'private chapter',
        type: 'highlight',
        color: 'yellow',
        updateTime: DateTime(2025),
      ),
    );
    expect(() => result.toMap(prefs.aiPrivacy), denied);
    await prefs.saveAiPrivacy({AiData.notes});
    expect(result.toMap(prefs.aiPrivacy), {'readerNote': 'my note'});
    await expectLater(
      NotesRepository(prefs.aiPrivacy).searchNotes(bookId: 1),
      denied,
    );
    await prefs.saveAiPrivacy({AiData.notes, AiData.bookText});
    await allowUses({AiExtra.quotes});
    final quoted = result.toMap(prefs.aiPrivacy);
    expect(quoted['content'], 'private quote');
    expect(quoted.containsKey('bookTitle'), isFalse);
    expect(quoted.containsKey('cfi'), isFalse);
    await prefs.saveAiPrivacy({AiData.notes, AiData.readingInfo});
    final metadata = result.toMap(prefs.aiPrivacy);
    expect(metadata['bookTitle'], 'private book');
    expect(metadata.containsKey('content'), isFalse);
    expect(metadata.containsKey('chapter'), isFalse);
    await prefs.saveAiPrivacy(AiData.values.toSet());
    final key = result.book.privacyKey;
    for (final data in [AiData.bookText, AiData.readingInfo]) {
      await prefs.saveAiBookRule(data, AiBookRule(blacklist: {key}));
    }
    expect(result.toMap(prefs.aiPrivacy), {'readerNote': 'my note'});
    await prefs.saveAiBookRule(AiData.notes, AiBookRule(blacklist: {key}));
    expect(() => result.toMap(prefs.aiPrivacy), denied);
  });

  test(
    'a lookup cannot send a second translation request after revocation',
    () async {
      await prefs.saveAiPrivacy({AiData.bookText});
      await allowUses({AiExtra.context});
      int calls = 0;
      final session = SelectionTranslation(alice, (_, messages) {
        calls++;
        return Stream.value('word');
      });
      addTearDown(session.close);
      await expectLater(
        session.translate(
          text: 'word here',
          from: LangListEnum.auto,
          to: LangListEnum.english,
          scope: TranslationScope.book,
          lookup: (word) async {
            await prefs.saveAiPrivacy({});
            return ['another word'];
          },
          onText: (_) {},
        ),
        denied,
      );
      expect(calls, 1);
    },
  );

  test('book rules are independent, private and preserved with the main switch off', () async {
    final first = Book.mock().copyWith(title: 'hidden title');
    final other = first.copyWith(id: 2);
    final a = first.privacyKey, b = other.privacyKey;
    expect(first.copyWith(title: 'renamed').privacyKey, a);
    expect(first.copyWith(createTime: DateTime(2020)).privacyKey, isNot(a));
    final rule = AiBookRule(
      onlyListed: true,
      whitelist: {a, b},
      blacklist: {b},
    );
    expect(rule.accepts(null), isFalse);
    expect(rule.choice(b), AiBookChoice.blacklist);
    expect(rule.whitelist, {a});
    await prefs.saveAiBookRule(AiData.bookText, rule);
    expect(prefs.aiPrivacy.allowed, isEmpty);
    await prefs.saveAiPrivacy(AiData.values.toSet());
    expect(prefs.aiPrivacy.permits(AiData.bookText, a), isTrue);
    expect(prefs.aiPrivacy.permits(AiData.bookText, b), isFalse);
    expect(prefs.aiPrivacy.permits(AiData.notes, b), isTrue);
    await prefs.saveAiPrivacy({});
    await prefs.initPrefs();
    expect(prefs.aiPrivacy.permits(AiData.bookText, a), isFalse);
    expect(prefs.aiPrivacy.rule(AiData.bookText).whitelist, {a});
    expect(
      prefs.prefs.getStringList('aiPrivacy').toString(),
      isNot(contains('hidden title')),
    );
    expect((await prefs.buildPrefsBackupMap()).toString(), isNot(contains(a)));
    await prefs.applyPrefsBackupMap({
      'aiPrivacy': {
        'type': 'stringList',
        'value': ['notes'],
      },
    });
    await prefs.initPrefs();
    expect(prefs.aiPrivacy.allowed, isEmpty);
    await prefs.saveAiPrivacy({AiData.bookText});
    expect(prefs.aiPrivacy.permits(AiData.bookText, b), isFalse);
    expect(
      AiPrivacy.fromPreference(['{"version":2,"enabled":["notes"]}']).allowed,
      isEmpty,
    );
  });

  test(
    'book restrictions apply to initial requests, queued jobs and tool rounds',
    () async {
      final a = Book.mock().privacyKey;
      final b = Book.mock().copyWith(id: 2).privacyKey;
      await prefs.saveAiPrivacy(AiData.values.toSet());
      await allowUses({AiExtra.quotes});
      final started = job([ReadingGrant.selection], bookKey: a);
      final pending = job([ReadingGrant.tools], tools: ['notes_search']);
      await pending.before(messages, ReadingGrant.tools);
      final saving = prefs.saveAiBookRule(
        AiData.bookText,
        AiBookRule(blacklist: {a}),
      );
      expect(started.current, isFalse);
      await saving;
      for (final key in [null, a]) {
        for (final grant in [
          ReadingGrant.selection,
          ReadingGrant.context,
          ReadingGrant.chapter,
          ReadingGrant.narration,
        ]) {
          final request = job([grant, ReadingGrant.web], bookKey: key);
          expect(() => request.prepare(messages, ReadingGrant.web), denied);
          expect(request.calls, 0);
        }
      }
      await job([
        ReadingGrant.selection,
      ], bookKey: b).before(messages, ReadingGrant.selection);
      await prefs.saveAiBookRule(AiData.bookText, const AiBookRule.basic());
      expect(() => pending.prepare(messages, ReadingGrant.tools), denied);
      expect(started.current, isFalse);
      await prefs.saveAiBookRule(
        AiData.readingInfo,
        AiBookRule(onlyListed: true, whitelist: {a}, uses: {AiExtra.activity}),
      );
      expect(prefs.aiPrivacy.allowsTool('tags_list'), isFalse);
      expect(prefs.aiPrivacy.allowsTool('bookshelf_organize'), isFalse);
      expect(prefs.aiPrivacy.allowsTool('reading_history'), isTrue);
      await prefs.saveAiBookRule(
        AiData.readingInfo,
        AiBookRule(onlyListed: true),
      );
      expect(prefs.aiPrivacy.allowsTool('reading_history'), isFalse);
      expect(prefs.aiPrivacy.permits(AiData.readingInfo, a), isFalse);
    },
  );

  test('selection only keeps independent book lists, revokes pending grants and never persists a shortcut', () async {
    final allowed = privacyBookKey(1, DateTime(2025));
    final deniedKey = privacyBookKey(2, DateTime(2025));
    await prefs.saveAllAiSwitches(true);
    for (final data in AiData.library) {
      await prefs.saveAiBookRule(
        data,
        AiBookRule(
          onlyListed: data != AiData.notes,
          whitelist: {allowed},
          blacklist: {deniedKey},
          uses: prefs.aiPrivacy.rule(data).uses,
        ),
      );
    }
    final before = prefs.aiPrivacy;
    expect(before.preset, AiPrivacyPreset.all);
    final pending = job([ReadingGrant.chapter], bookKey: allowed);
    pending.prepare(messages, ReadingGrant.chapter);
    var calls = 0;
    final client = ModelHttpClient(
      pending,
      transport: MockClient((_) async {
        calls++;
        return http.Response('', 200);
      }),
    );
    addTearDown(client.close);
    final save = prefs.applyAiPrivacyPreset(
      AiPrivacyPreset.selection,
      expected: before,
    );
    expect(pending.current, isFalse);
    expect(prefs.aiPrivacy.allowed, isEmpty);
    expect(await save, isTrue);
    expect(prefs.aiPrivacy.preset, AiPrivacyPreset.selection);
    await expectLater(
      client.post(Uri.parse(alice.url), body: 'blocked'),
      denied,
    );
    expect(calls, 0);
    await prefs.initPrefs();
    final after = prefs.aiPrivacy;
    expect(after.preset, AiPrivacyPreset.selection);
    expect(after.allowed, {AiData.bookText});
    expect(after.canGeneratePrompt, isFalse);
    for (final data in AiData.values) {
      final old = before.rule(data);
      final rule = after.rule(data);
      expect(rule.uses, isEmpty);
      expect(rule.onlyListed, old.onlyListed);
      expect(rule.whitelist, old.whitelist);
      expect(rule.blacklist, old.blacklist);
    }
    expect(after.permits(AiData.bookText, allowed), isTrue);
    for (final source in [deniedKey, null, 'unknown']) {
      expect(
        () => job([
          ReadingGrant.selection,
        ], bookKey: source).prepare(messages, ReadingGrant.selection),
        denied,
      );
    }
    for (final grant in ReadingGrant.values.where(
      (g) => g.data != null && g != ReadingGrant.selection,
    )) {
      expect(
        () => job([grant], bookKey: allowed).prepare(messages, grant),
        denied,
      );
    }
    await job([
      ReadingGrant.selection,
    ], bookKey: allowed).before(messages, ReadingGrant.selection);
    expect(
      prefs.prefs.getStringList('aiPrivacy')!.single,
      isNot(contains('preset')),
    );
    expect(await prefs.buildPrefsBackupMap(), isNot(contains('aiPrivacy')));
    await prefs.saveAllAiSwitches(true);
    expect(pending.current, isFalse);
  });

  test(
    'a preset cannot override edits, a failed write or an empty allowlist',
    () async {
      final closed = prefs.aiPrivacy;
      expect(closed.preset, AiPrivacyPreset.off);
      await prefs.saveAiBookRule(
        AiData.bookText,
        AiBookRule(onlyListed: true, uses: {AiExtra.pdf}),
      );
      final custom = prefs.aiPrivacy;
      expect(custom.preset, isNull);
      expect(
        await prefs.applyAiPrivacyPreset(AiPrivacyPreset.all, expected: closed),
        isFalse,
      );
      expect(prefs.aiPrivacy, same(custom));
      expect(
        await prefs.applyAiPrivacyPreset(
          AiPrivacyPreset.selection,
          expected: custom,
        ),
        isTrue,
      );
      expect(prefs.aiPrivacy.available(AiData.bookText), isFalse);
      expect(prefs.aiPrivacy.rule(AiData.bookText).empty, isTrue);
      await prefs.saveAiPrivacy({AiData.notes});
      final original = prefs.prefs;
      addTearDown(() => prefs.prefs = original);
      prefs.prefs = _RejectWrites();
      final saving = prefs.applyAiPrivacyPreset(
        AiPrivacyPreset.selection,
        expected: prefs.aiPrivacy,
      );
      expect(prefs.aiPrivacy.allowed, isEmpty);
      expect(await saving, isFalse);
      expect(prefs.aiPrivacy.preset, AiPrivacyPreset.off);
      expect(prefs.aiPrivacy.rule(AiData.bookText).empty, isTrue);
    },
  );

  test(
    'book checkboxes edit the active rule and preserve every other exception',
    () {
      final first = privacyBookKey(1, DateTime(2025));
      final second = privacyBookKey(2, DateTime(2025));
      final old = AiBookRule(blacklist: {second}, uses: {AiExtra.context});
      expect(old.withBookAllowed(first, true), same(old));
      expect(() => old.withBookAllowed('wrong', false), throwsFormatException);
      final blocked = old.withBookAllowed(first, false);
      expect(blocked.blacklist, {first, second});
      expect(blocked.withBookAllowed(first, true).blacklist, {second});
      final limited = blocked
          .change(onlyListed: true)
          .withBookAllowed(first, true);
      expect(limited.whitelist, {first});
      expect(limited.blacklist, {second});
      expect(limited.uses, {AiExtra.context});
      expect(limited.accepts(null), isFalse);
      expect(limited.withBookAllowed(first, false).empty, isTrue);
      expect(limited.withBookAllowed(first, false).blacklist, {second});
    },
  );

  test('optional uses can be disabled while leaving selected passages and personal notes available', () async {
    final book = Book.mock();
    final key = book.privacyKey;
    await prefs.saveAiPrivacy(AiData.values.toSet());
    for (final use in AiExtra.values) {
      expect(prefs.aiPrivacy.available(use.data, use), isFalse);
    }
    await prefs.initPrefs();
    final scope = prefs.aiPrivacy;
    expect(scope.permits(AiData.bookText, key, AiExtra.pdf), isFalse);
    expect(scope.allowsTool('book_content_search'), isFalse);
    expect(scope.allowsTool('current_reading_metadata'), isFalse);
    expect(scope.allowsTool('bookshelf_lookup'), isTrue);
    expect(scope.allowsTool('notes_search'), isTrue);
    final metadata = BookSearchResult(book).toMap(scope);
    expect(metadata, isNot(contains('readingPercentage')));
    expect(metadata, isNot(contains('lastReadPosition')));
    for (final grant in [
      ReadingGrant.visible,
      ReadingGrant.ahead,
      ReadingGrant.examples,
      ReadingGrant.context,
      ReadingGrant.chapter,
      ReadingGrant.book,
      ReadingGrant.narration,
      ReadingGrant.notes,
      ReadingGrant.statistics,
    ]) {
      expect(() => job([grant], bookKey: key).prepare(messages, grant), denied);
    }
    await job([
      ReadingGrant.selection,
    ], bookKey: key).before(messages, ReadingGrant.selection);
    await job([
      ReadingGrant.bookInfo,
    ], bookKey: key).before(messages, ReadingGrant.bookInfo);
  });

  testWidgets(
    'search and move books between lists without granting the category',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(350, 650));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final a = Book.mock().copyWith(title: 'A book', author: 'Private author');
      final b = Book.mock().copyWith(title: 'B book', id: 2);
      var attempts = 0;
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('zh'),
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: Scaffold(
            body: AiPrivacySettings(
              loadBooks: () async {
                if (++attempts == 1) throw StateError('Library not ready');
                return [a, b];
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> tap(String key) async {
        final finder = find.byKey(ValueKey('privacy-$key'));
        await tester.ensureVisible(finder);
        await tester.pumpAndSettle();
        await tester.tap(finder);
        await tester.pumpAndSettle();
      }

      expect(find.byKey(const ValueKey('privacy-rules-bookText')), findsNothing);
      await tap('expand-bookText');
      expect(prefs.aiPrivacy.allowed, isEmpty);
      expect(attempts, 0);
      await tap('rules-bookText');
      await tap('retry-books');
      expect(attempts, 2);
      expect(prefs.aiPrivacy.allowed, isEmpty);
      await tap('only-listed');
      expect(prefs.aiPrivacy.rule(AiData.bookText).empty, isTrue);
      await tester.enterText(
        find.byKey(const ValueKey('privacy-search')),
        'PRIVATE',
      );
      await tester.pumpAndSettle();
      expect(find.text(b.title), findsNothing);
      await tap('book-1');
      await tap('choice-whitelist');
      expect(prefs.aiPrivacy.allowed, isEmpty);
      expect(prefs.aiPrivacy.rule(AiData.bookText).whitelist, {a.privacyKey});
      await tap('book-1');
      await tap('choice-blacklist');
      expect(prefs.aiPrivacy.rule(AiData.bookText).whitelist, isEmpty);
      expect(prefs.aiPrivacy.rule(AiData.bookText).blacklist, {a.privacyKey});
      await tap('filter-menu');
      await tap('filter-blacklist');
      await tap('clear-list');
      expect(prefs.aiPrivacy.rule(AiData.bookText).blacklist, {a.privacyKey});
      await tap('confirm-clear');
      expect(prefs.aiPrivacy.rule(AiData.bookText).blacklist, isEmpty);
      expect(prefs.aiPrivacy.rule(AiData.bookText).onlyListed, isTrue);
      expect(find.byKey(const ValueKey('privacy-use-pdf')), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tap('use-pdf');
      expect(prefs.aiPrivacy.rule(AiData.bookText).uses, {AiExtra.pdf});
      expect(prefs.aiPrivacy.allowed, isEmpty);
      await tap('bookText');
      expect(prefs.aiPrivacy.permits(AiData.bookText, a.privacyKey), isFalse);
      expect(prefs.aiPrivacy.permits(AiData.bookText, b.privacyKey), isFalse);
      expect(tester.takeException(), isNull);
    },
  );

  for (final language in ['zh', 'en']) {
    testWidgets(
      'all switches require consent and keep per-book limits ($language)',
      (tester) async {
        final locale = Locale(language);
        await tester.binding.setSurfaceSize(const Size(320, 590));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final blocked = privacyBookKey(7, DateTime(2025));
        final allowed = privacyBookKey(8, DateTime(2025));
        final scope = AiBookRule(
          onlyListed: true,
          whitelist: {allowed},
          blacklist: {blocked},
        );
        await prefs.saveAiBookRule(AiData.bookText, scope);
        await prefs.saveAiBookRule(
          AiData.readingInfo,
          AiBookRule(onlyListed: true),
        );
        prefs.enabledAiToolIds = ['reading_history', 'calculator'];
        await tester.pumpWidget(
          MaterialApp(
            locale: locale,
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            theme: ThemeData.dark(),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: const TextScaler.linear(1.6)),
              child: child!,
            ),
            home: const Scaffold(body: AiPrivacySettings()),
          ),
        );
        await tester.pumpAndSettle();
        Future<void> tap(String id) async {
          final target = find.byKey(ValueKey('privacy-$id'));
          await tester.ensureVisible(target);
          await tester.pumpAndSettle();
          await tester.tap(target);
          await tester.pumpAndSettle();
        }

        await tap('allow-all');
        expect(prefs.aiPrivacy.allowed, isEmpty);
        expect(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.textContaining('PDF'),
          ),
          findsOneWidget,
        );
        await tap('cancel-all');
        expect(prefs.aiPrivacy.allowed, isEmpty);
        await tap('allow-all');
        await tap('confirm-all');
        expect(prefs.aiPrivacy.allSwitchesOn, isTrue);
        expect(prefs.aiPrivacy.canGeneratePrompt, isTrue);
        await prefs.initPrefs();
        expect(prefs.aiPrivacy.allSwitchesOn, isTrue);
        expect(prefs.aiPrivacy.rule(AiData.bookText).whitelist, {allowed});
        expect(prefs.aiPrivacy.rule(AiData.bookText).blacklist, {blocked});
        expect(
          prefs.aiPrivacy.permits(AiData.bookText, blocked, AiExtra.pdf),
          isFalse,
        );
        expect(
          prefs.aiPrivacy.permits(AiData.bookText, allowed, AiExtra.pdf),
          isTrue,
        );
        expect(
          prefs.aiPrivacy.permits(AiData.bookText, null, AiExtra.chapters),
          isFalse,
        );
        expect(prefs.enabledAiToolIds, ['reading_history', 'calculator']);
        expect(prefs.availableAiToolIds, ['calculator']);
        expect(prefs.hasToolApprovals, isFalse);
        await tap('deny-all');
        expect(prefs.aiPrivacy.allowed, isEmpty);
        expect(prefs.aiPrivacy.rule(AiData.bookText).blacklist, {blocked});
        expect(prefs.aiPrivacy.rule(AiData.bookText).whitelist, {allowed});
        for (final data in AiData.values) {
          expect(prefs.aiPrivacy.rule(data).uses, isEmpty);
        }
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'settings search opens the shared page with independent toggles and one-tap revocation',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(350, 650));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await prefs.saveChatTools(alice, ['calculator']);
      await prefs.setReadingAnalysisApprovedScope('previous approval');
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('zh'),
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: Scaffold(
            body: Builder(
              builder: (context) {
                final links = settingsIndex(context);
                final match = SettingLink.search(
                  links,
                  '图书原文',
                  L10n.of(context),
                ).first;
                expect(match.area, SettingsArea.privacy);
                return TextButton(
                  onPressed: () => match.open(context),
                  child: const Text('打开'),
                );
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
      expect(find.byType(AiPrivacySettings), findsOneWidget);
      expect(find.text('未允许共享书库数据'), findsOneWidget);
      Future<void> tap(String key) async {
        final target = find.byKey(ValueKey('privacy-$key'));
        await tester.ensureVisible(target);
        await tester.pumpAndSettle();
        await tester.tap(target);
        await tester.pumpAndSettle();
      }

      await tap('bookText');
      await tap('notes');
      await tap('bookText');
      expect(prefs.aiPrivacy.allowed, {AiData.notes});
      await tap('readingInfo');
      expect(prefs.aiPrivacy.allowed, {AiData.notes, AiData.readingInfo});
      await tap('deny-all');
      expect(prefs.aiPrivacy.allowed, isEmpty);
      for (final label in ['全部撤销', '恢复提醒']) {
        final target = find.text(label);
        await tester.ensureVisible(target);
        await tester.pumpAndSettle();
        await tester.tap(target);
        await tester.pumpAndSettle();
      }
      expect(prefs.hasToolApprovals, isFalse);
      expect(prefs.readingAnalysisApprovedScope, isNull);
      expect(prefs.aiPrivacy.allowed, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );
}
