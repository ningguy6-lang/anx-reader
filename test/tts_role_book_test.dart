import 'dart:convert';
import 'dart:io';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/dao/database.dart';
import 'package:anx_reader/models/book.dart';
import 'package:anx_reader/service/ai/privacy.dart';
import 'package:anx_reader/service/tts/models/tts_role.dart';
import 'package:anx_reader/service/tts/models/tts_voice.dart';
import 'package:anx_reader/service/tts/tts_role_book.dart';
import 'package:anx_reader/service/tts/tts_roles.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'ai_delivery_test.dart' show alice, answer;
import 'ai_permissions.dart';

const _voices = [
  TtsVoice(shortName: 'N', name: 'Narrator', locale: 'zh-CN'),
  TtsVoice(shortName: 'A', name: 'Alice', locale: 'zh-CN'),
  TtsVoice(shortName: 'B', name: 'Bob', locale: 'zh-CN'),
];

Future<TtsRoleLine> _read(
  TtsRoleBook book, {
  bool assisted = false,
  String text = '林：“原文不应写进角色表。”',
  String? cfi,
}) async {
  final cast = TtsCast('N', _voices);
  await cast.restore(book);
  final session = TtsRoleSession(
    cast: cast,
    mode: assisted ? TtsRoleMode.assisted : TtsRoleMode.direct,
    bookKey: book.bookKey,
    preview: () async => [],
    positions: () => [cfi],
    onFallback: () => fail('unexpected fallback'),
  );
  return (await session.take(text, () => true))!;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  late Database db;
  late Directory dir;
  late Book first, second;
  TtsRoleBook scope(Book book, [String service = 'openai']) =>
      TtsRoleBook(book.id, book.privacyKey, service, database: db);

  Future<void> open() async {
    db = await databaseFactoryFfi.openDatabase('${dir.path}/books.db');
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'aiPrivacy': privacyFixture({AiExtra.narration}),
    });
    await Prefs().initPrefs();
    Prefs().saveAiProviders([alice]);
    Prefs().selectedAiService = alice.id;
    dir = await Directory.systemTemp.createTemp('reader_cast_');
    await open();
    await db.execute(createBookSQL);
    first = Book.mock();
    second = first.copyWith(id: 2);
    for (final book in [first, second]) {
      await db.insert('tb_books', {
        'id': book.id,
        'title': book.title,
        'create_time': book.createTime.toIso8601String(),
        'update_time': book.updateTime.toIso8601String(),
      });
    }
  });

  tearDown(() async {
    if (db.isOpen) await db.close();
    await dir.delete(recursive: true);
  });

  test('a spoken correction sticks to one occurrence and the chosen voice after reopening', () async {
    const source = '林：“说过的原句。”';
    const cfi = 'book-chapter-private-location';
    final book = scope(first);
    await book.save(
      const TtsRoleProfile('杨', voiceOverride: 'B', promptOverride: '自定义私有提示'),
    );
    await book.editAliases('杨', add: {'小杨'}, split: {});
    final cast = TtsCast('N', _voices);
    await cast.restore(book);
    final original = await _read(book, text: source, cfi: cfi);
    final corrected = await cast.correct(TtsSpeaking(original, 1), '小杨');
    expect(corrected.parts.first, same(original.parts.first));
    expect(corrected.parts.last.text, original.parts.last.text);
    expect(corrected.parts.last.speaker, '杨');
    expect(corrected.parts.last.voice, 'B');
    expect(corrected.parts.last.prompt, '自定义私有提示');
    await db.close();
    await open();
    final reopened = scope(first);
    final rows = await db.query('tb_tts_speaker_edits');
    expect(rows, hasLength(1));
    for (final word in [cfi, '说过的原句', '自定义私有提示']) {
      expect(rows.toString(), isNot(contains(word)));
    }
    expect(
      (await _read(reopened, text: source, cfi: cfi)).parts.last.voice,
      'B',
    );
    expect(
      (await _read(reopened, text: source, cfi: 'another')).parts.last.speaker,
      '林',
    );
    expect(
      (await _read(reopened, text: '林：“其他内容。”', cfi: cfi)).parts.last.speaker,
      '林',
    );
    expect(
      (await _read(scope(second), text: source, cfi: cfi)).parts.last.speaker,
      '林',
    );
    expect(
      (await _read(
        scope(first, 'azure'),
        text: source,
        cfi: cfi,
      )).parts.last.speaker,
      '杨',
    );
    final requests = <Map>[];
    await http.runWithClient(
      () async {
        final reread = await _read(
          reopened,
          assisted: true,
          text: source,
          cfi: cfi,
        );
        expect(
          reread.parts.last.speaker,
          '杨',
          reason: 'the model cannot undo a correction',
        );
        expect(requests.single['fixedSpeakers'], {'1': '杨'});
        final next = await _read(
          reopened,
          assisted: true,
          text: '林：“新台词。”',
          cfi: 'after',
        );
        expect(next.parts.last.speaker, '林');
        expect(requests.last['fixedSpeakers'], isNull);
        expect(requests.last['corrections'], [
          {
            'speaker': '杨',
            'guessed': '林',
            'label': '林',
            'after': ['narrator'],
          },
        ]);
        for (final word in [
          cfi,
          '说过的原句',
          '自定义私有提示',
          reopened.bookKey,
          rows.single['location'],
        ]) {
          expect(requests.last.toString(), isNot(contains(word)));
        }
        expect(
          (await reopened.load()).where((r) => r.name == '林'),
          hasLength(1),
        );
        await Prefs().saveAiPrivacy({});
        await expectLater(
          _read(reopened, assisted: true, text: source, cfi: cfi),
          throwsA(isA<AiPrivacyDenied>()),
        );
        expect(requests, hasLength(2));
      },
      () => MockClient((req) async {
        final body = jsonDecode(utf8.decode(req.bodyBytes));
        requests.add(jsonDecode(body['messages'].last['content']));
        return answer(
          jsonEncode({
            'speakers': ['narrator', '林'],
            'aliases': {'林': '杨'},
          }),
        );
      }),
    );
    await reopened.editAliases('杨先生', add: {'杨'}, split: {});
    expect(
      (await _read(reopened, text: source, cfi: cfi)).parts.last.speaker,
      '杨先生',
    );
    await db.delete('tb_books', where: 'id = 1');
    expect(await db.query('tb_tts_speaker_edits'), isEmpty);
  });

  test('correcting a line twice supersedes the first choice, unlocated turns stay local to playback', () async {
    final book = scope(first);
    final cast = TtsCast('N', _voices);
    await cast.restore(book);
    final original = await _read(book, cfi: '1');
    final once = await cast.correct(TtsSpeaking(original, 1), '小吴');
    final twice = await cast.correct(TtsSpeaking(once, 1), narratorRole);
    expect(twice.parts.last.speaker, narratorRole);
    expect((await book.loadEdits()).single.speaker, narratorRole);
    final other = await _read(book);
    await cast.correct(TtsSpeaking(other, 1), '小吴');
    expect(await book.loadEdits(), hasLength(1));
    expect((await _read(book)).parts.last.speaker, '林');
    expect((await _read(book, cfi: '1')).parts.last.speaker, narratorRole);
  });

  test('only six recent decisions are shared while older exact locations still win locally', () async {
    final book = scope(first);
    final cast = TtsCast('N', _voices);
    await cast.restore(book);
    const text = '“好。”';
    for (var i = 0; i < 7; i++) {
      final line = await _read(book, text: text, cfi: 'position-$i');
      await cast.correct(TtsSpeaking(line, 0), '人物$i');
    }
    await db.close();
    await open();
    final requests = <Map>[];
    await http.runWithClient(
      () async {
        final exact = await _read(
          scope(first),
          text: text,
          cfi: 'position-0',
          assisted: true,
        );
        expect(exact.parts.single.speaker, '人物0');
        expect(requests.single['fixedSpeakers'], {'0': '人物0'});
        final corrections = (requests.single['corrections'] as List)
            .cast<Map>();
        expect(corrections.map((e) => e['speaker']), [
          for (var i = 1; i < 7; i++) '人物$i',
        ]);
        await _read(
          scope(second),
          text: text,
          cfi: 'position-0',
          assisted: true,
        );
        expect(requests.last.containsKey('corrections'), isFalse);
        expect(requests.last.containsKey('fixedSpeakers'), isFalse);
        expect(requests.last.toString(), isNot(contains('人物')));
      },
      () => MockClient((req) async {
        final body = jsonDecode(utf8.decode(req.bodyBytes));
        requests.add(jsonDecode(body['messages'].last['content']));
        return answer(
          jsonEncode({
            'speakers': [narratorRole],
          }),
        );
      }),
    );
  });

  test('merging whole groups keeps one primary voice per engine and restores prior voices on split', () async {
    final book = scope(first);
    const primary = TtsRoleProfile(
      '林青',
      voiceOverride: 'B',
      promptOverride: '沉稳',
    );
    await book.save(primary);
    await book.save(
      const TtsRoleProfile('小林', voiceOverride: 'A', promptOverride: '激动'),
    );
    await scope(first, 'azure').save(primary.edit('C', '温和'));
    await book.editAliases('小林', add: {'林医生'}, split: {});
    await book.editAliases('林青', add: {'小林', '林大夫'}, split: {});
    await db.close();
    await open();
    final role = (await scope(first).load()).single;
    expect(role.name, '林青');
    expect(role.aliases, {'小林', '林医生', '林大夫'});
    for (final name in [role.name, ...role.aliases]) {
      final source = '$name说：“现在走吧。”';
      final line = await _read(scope(first), text: source);
      expect(line.parts.map((p) => p.text).join(), source);
      expect(line.parts.last.voice, 'B');
      expect(line.parts.last.prompt, '沉稳');
      final other = await _read(scope(first, 'azure'), text: source);
      expect(other.parts.last.voice, 'C');
      expect(other.parts.last.prompt, '温和');
    }
    expect(await scope(second).load(), isEmpty);
    await scope(first).editAliases('林青', add: {}, split: {'小林'});
    final restored = await _read(scope(first), text: '小林：“好。”');
    expect(restored.parts.last.voice, 'A');
    expect(restored.parts.last.prompt, '激动');
    await scope(first).editAliases('小林', add: {'林医生'}, split: {});
    expect((await _read(scope(first), text: '林医生：“好。”')).parts.last.voice, 'A');
    expect((await _read(scope(first), text: '林大夫：“好。”')).parts.last.voice, 'B');
    await scope(first).editAliases('林青', add: {'Dr. Lin'}, split: {});
    final international = await _read(scope(first), text: 'Dr. Lin: Welcome.');
    expect(international.parts.last.voice, 'B');
    expect(international.parts.last.text, 'Welcome.');
    await db.delete('tb_books', where: 'id = 1');
    expect(await db.query('tb_tts_aliases'), isEmpty);
  });

  test('automatic alias learning reuses the existing model call and is remembered by later AI and direct narration', () async {
    final book = scope(first);
    await book.save(
      const TtsRoleProfile('林青', voiceOverride: 'B', promptOverride: '自定义私有提示'),
    );
    await scope(second).editAliases('别人', add: {'他书特有称呼'}, split: {});
    final requests = <Map>[];
    const source = '林医生：“请坐。”';
    await http.runWithClient(
      () async {
        final learned = await _read(book, assisted: true, text: source);
        expect(learned.parts.last.voice, 'B');
        expect(learned.parts.last.prompt, '自定义私有提示');
        expect(requests, hasLength(1));
        expect((await book.load()).single.aliases, {'林医生'});
        final direct = await _read(book, text: source);
        expect(direct.parts.last.voice, 'B');
        expect(requests, hasLength(1));
        final remembered = await _read(book, assisted: true, text: source);
        expect(remembered.parts.last.prompt, '自定义私有提示');
        expect(requests.last['aliases'], {'林医生': '林青'});
        expect(requests.last['known'], ['林青']);
        expect(requests.last.toString(), isNot(contains('自定义私有提示')));
        expect(requests.last.toString(), isNot(contains('他书特有称呼')));
        expect(requests.last.toString(), isNot(contains(book.bookKey)));
        await book.editAliases('林青', add: {}, split: {'林医生'});
        await book.remember([], aliases: {'林医生': '林青'});
        final separate = await _read(book, assisted: true, text: source);
        expect(separate.parts.last.voice, 'A');
        expect(separate.parts.last.prompt, isEmpty);
        expect(requests.last['keepSeparate'], containsAll(['林医生', '林青']));
        expect(await book.load(), hasLength(2));
        expect(
          (await book.load()).every((role) => role.aliases.isEmpty),
          isTrue,
        );
      },
      () => MockClient((request) async {
        final body = jsonDecode(utf8.decode(request.bodyBytes));
        requests.add(jsonDecode(body['messages'].last['content']));
        return answer(
          jsonEncode({
            'speakers': ['narrator', requests.length == 2 ? '林医生' : '林青'],
            'aliases': {'林医生': '林青', '凭空杜撰的称呼': '林青', 'narrator': '林青'},
          }),
        );
      }),
    );
  });

  test('false, cyclic and conflicting suggestions do not modify a manually merged group', () async {
    final book = scope(first);
    await book.save(const TtsRoleProfile('王明', voiceOverride: 'B'));
    await book.save(const TtsRoleProfile('王海', voiceOverride: 'A'));
    await book.editAliases('王明', add: {'小王'}, split: {});
    await http.runWithClient(
      () async {
        final line = await _read(
          book,
          assisted: true,
          text: '小王：“甲乙，王海，他来了吗？”',
        );
        expect(line.parts.last.voice, 'B');
        final saved = await book.load();
        expect(saved, hasLength(2));
        expect(saved.first.aliases, {'小王'});
        expect(saved.last.aliases, isEmpty);
      },
      () => MockClient(
        (_) async => answer(
          jsonEncode({
            'speakers': ['narrator', '王海'],
            'aliases': {'小王': '王海', '甲': '乙', '乙': '甲', '他': '王海', '王海': '王明'},
          }),
        ),
      ),
    );
    await expectLater(
      book.editAliases(narratorRole, add: {'小王'}, split: {}),
      throwsFormatException,
    );
    await expectLater(
      book.editAliases('王明', add: {'王明'}, split: {}),
      throwsFormatException,
    );
    await expectLater(
      book.editAliases('小王', add: {'王明'}, split: {}),
      throwsStateError,
    );
  });

  test('alias context cannot use a different book grant or pass a revoked permission', () async {
    final book = scope(first);
    await book.editAliases('林青', add: {'林医生'}, split: {});
    final cast = TtsCast('N', _voices);
    await cast.restore(book);
    var sent = 0;
    TtsRoleSession session(String key) => TtsRoleSession(
      mode: TtsRoleMode.assisted,
      cast: cast,
      bookKey: key,
      preview: () async => [],
      onFallback: () => fail('permission denial must not trigger fallback'),
    );
    await http.runWithClient(
      () async {
        await expectLater(
          session(second.privacyKey).take('林医生：“好。”', () => true),
          throwsA(isA<AiPrivacyDenied>()),
        );
        final pending = session(first.privacyKey);
        await Prefs().saveAiBookRule(
          AiData.bookText,
          AiBookRule(blacklist: {first.privacyKey}, uses: {AiExtra.narration}),
        );
        await expectLater(
          pending.take('林医生：“好。”', () => true),
          throwsA(isA<AiPrivacyDenied>()),
        );
        await expectLater(
          _read(book, assisted: true),
          throwsA(isA<AiPrivacyDenied>()),
        );
        expect(sent, 0);
      },
      () => MockClient((_) async {
        sent++;
        return answer('{}');
      }),
    );
  });

  test('cast and narrator survive a database reopen and book rename', () async {
    final book = scope(first);
    final initial = await _read(book);
    expect(initial.parts.last.voice, 'A');
    final actor = (await book.load()).single;
    expect(actor.name, '林');
    await book.save(actor.edit('B', '温和，有停顿'));
    await book.save(
      const TtsRoleProfile(
        narratorRole,
        voiceOverride: 'A',
        promptOverride: '旁白沉稳',
      ),
    );
    await db.update('tb_books', {'title': 'Renamed'}, where: 'id = 1');
    await db.close();
    await open();
    final renamed = Book.fromDb(
      (await db.query('tb_books', where: 'id = 1')).single,
    );
    final reopened = scope(renamed);
    expect((await db.query('tb_tts_roles')).toString(), isNot(contains('原文')));
    expect(
      (await Prefs().buildPrefsBackupMap()).toString(),
      isNot(contains('温和')),
    );
    final result = await _read(reopened);
    expect(result.parts.map((v) => v.voice), ['A', 'B']);
    expect(result.parts.map((v) => v.prompt), ['旁白沉稳', '温和，有停顿']);
    expect(result.parts.map((v) => v.text).join(), initial.text);
    final profile = (await reopened.load()).first;
    expect(profile.autoVoice, 'A');
    await reopened.save(profile.edit(null, null));
    expect((await _read(reopened)).parts.last.voice, 'A');
    await reopened.remove('林');
    expect((await reopened.load()).single.name, narratorRole);
  });

  test('same names stay independent across books and providers, hard deletion removes all cast entries for one book', () async {
    await scope(first).save(const TtsRoleProfile('林', voiceOverride: 'B'));
    await scope(
      first,
      'azure',
    ).save(const TtsRoleProfile('林', voiceOverride: 'C'));
    expect(await scope(second).load(), isEmpty);
    expect((await _read(scope(second))).parts.last.voice, 'A');
    expect((await _read(scope(first))).parts.last.voice, 'B');
    expect((await _read(scope(first, 'azure'))).parts.last.voice, 'C');
    await db.update('tb_books', {'is_deleted': 1}, where: 'id = 1');
    expect((await scope(first).load()).single.voice, 'B');
    await db.delete('tb_books', where: 'id = 1');
    expect(await scope(first).load(), isEmpty);
    expect(await scope(first, 'azure').load(), isEmpty);
    expect((await scope(second).load()).single.name, '林');
  });

  test('model receives names only, late classification preserves manual edits and reset restores the generated voice', () async {
    final book = scope(first);
    final requests = <Map>[];
    await http.runWithClient(
      () async {
        final original = await _read(book, assisted: true);
        expect(original.parts.last.prompt, '轻快');
        final profile = (await book.load()).single;
        await book.save(profile.edit('B', '用户的私有提示词'));
        await book.remember([
          const TtsRoleProfile('林', autoVoice: 'N', autoPrompt: '晚到的结果'),
        ]);
        final edited = await _read(book, assisted: true);
        expect(edited.parts.last.voice, 'B');
        expect(edited.parts.last.prompt, '用户的私有提示词');
        expect(requests.last['known'], ['林']);
        expect(requests.last.toString(), isNot(contains('用户的私有提示词')));
        await book.save(profile.edit(null, ''));
        expect((await _read(book, assisted: true)).parts.last.prompt, isEmpty);
        await book.save(profile.edit(null, null));
        final reset = await _read(book, assisted: true);
        expect(reset.parts.last.voice, original.parts.last.voice);
        expect(reset.parts.last.prompt, '轻快');
      },
      () => MockClient((req) async {
        final body = jsonDecode(utf8.decode(req.bodyBytes));
        requests.add(jsonDecode(body['messages'].last['content']));
        return answer(
          jsonEncode({
            'cast': [
              {'name': '林', 'prompt': requests.length == 1 ? '轻快' : '改成低沉'},
            ],
            'speakers': ['narrator', '林'],
          }),
        );
      }),
    );
  });

  test(
    'a named role keeps its assignment beyond the model context window',
    () async {
      final book = scope(first);
      await book.save(const TtsRoleProfile('林', voiceOverride: 'B'));
      await book.remember(
        List.generate(52, (i) => TtsRoleProfile('other$i', autoVoice: 'N')),
      );
      expect((await _read(book)).parts.last.voice, 'B');
      expect(await book.load(), hasLength(53));
    },
  );
}
