import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/service/ai/privacy.dart';
import 'package:anx_reader/service/tts/azure_tts_backend.dart';
import 'package:anx_reader/service/tts/base_tts.dart';
import 'package:anx_reader/service/tts/cloud_tts.dart';
import 'package:anx_reader/service/tts/models/tts_role.dart';
import 'package:anx_reader/service/tts/models/tts_sentence.dart';
import 'package:anx_reader/service/tts/models/tts_voice.dart';
import 'package:anx_reader/service/tts/online_tts.dart';
import 'package:anx_reader/service/tts/openai_tts_backend.dart';
import 'package:anx_reader/service/tts/system_tts.dart';
import 'package:anx_reader/service/tts/tts_role_book.dart';
import 'package:anx_reader/service/tts/tts_roles.dart';
import 'package:anx_reader/service/tts/tts_service.dart';
import 'package:anx_reader/service/tts/tts_service_provider.dart';
import 'package:anx_reader/service/tts/tts_text_buffer.dart';
import 'package:anx_reader/service/vault/device_store.dart';
import 'package:anx_reader/widgets/reading_page/tts_role_control.dart';
import 'package:anx_reader/widgets/reading_page/tts_role_manager.dart';
import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'ai_delivery_test.dart' show alice, bob, answer;
import 'ai_permissions.dart';

const _voices = [
  TtsVoice(shortName: 'N', name: 'Narrator', locale: 'zh-CN'),
  TtsVoice(shortName: 'Z', name: 'Other language', locale: 'en-US'),
  TtsVoice(shortName: 'A', name: 'A', locale: 'zh-CN', gender: 'female'),
  TtsVoice(shortName: 'B', name: 'B', locale: 'zh-CN', gender: 'male'),
];
const _cast = [
  {'name': '林', 'prompt': '轻快活泼', 'gender': 'female', 'pitch': 1.8},
  {'name': '杨', 'prompt': '低沉平和', 'gender': 'male', 'rate': 0.2},
];

class _Store extends Fake implements DeviceStore {
  @override
  Future<String?> read() async => 'fixture';
}

class _Audio extends Fake implements AudioPlayer {
  final events = StreamController<void>.broadcast();
  final played = <int>[];
  @override
  Future<void> setAudioContext(AudioContext ctx) async {}
  @override
  Stream<void> get onPlayerComplete => events.stream;
  @override
  Future<void> setReleaseMode(ReleaseMode mode) async {}
  @override
  Future<void> setVolume(double volume) async {}
  @override
  Future<void> pause() async {}
  @override
  Future<void> resume() async {}
  @override
  Future<void> play(
    Source source, {
    double? volume,
    double? balance,
    AudioContext? ctx,
    Duration? position,
    PlayerMode? mode,
  }) async {
    played.add((source as BytesSource).bytes.single);
  }

  @override
  Future<void> dispose() async => events.close();
}

class _Backend extends TtsServiceProvider {
  @override
  TtsService get service => TtsService.doubao;
  @override
  String getLabel(BuildContext context) => 'test';
  @override
  String getSelectedVoice() => 'N';
  @override
  Future<List<TtsVoice>> getVoices() async => _voices;
  final sent = <TtsRolePart>[];
  final previews = <bool>[];
  final responses = <Completer<Uint8List>>[];
  @override
  Future<Uint8List> speak(
    String text,
    String? voice,
    double rate,
    double pitch, {
    bool preview = false,
    TtsRoleRequest? role,
    String? bookKey,
  }) {
    previews.add(preview);
    sent.add(role!.parts.single);
    final gate = Completer<Uint8List>();
    responses.add(gate);
    return gate.future;
  }

  void finish(int i) => responses[i].complete(Uint8List.fromList([i]));
}

class _Book extends TtsRoleBook {
  _Book() : super(1, 'fixture', 'doubao');
  final actors = <String, TtsRoleProfile>{};
  final changes = <(String, Set<String>, Set<String>)>[];

  @override
  Future<void> editAliases(
    String target, {
    required Set<String> add,
    required Set<String> split,
  }) async {
    changes.add((target, add, split));
    final original = actors[target]!;
    for (final name in add) {
      actors.remove(name);
    }
    await save(
      TtsRoleProfile(
        target,
        aliases: {...original.aliases.difference(split), ...add},
        voiceOverride: original.voiceOverride,
        promptOverride: original.promptOverride,
      ),
    );
  }

  @override
  Future<List<TtsRoleProfile>> load() async => actors.values.toList();

  final edits = <TtsSpeakerEdit>[];

  @override
  Future<List<TtsSpeakerEdit>> loadEdits() async => edits;

  @override
  Future<void> saveEdit(TtsSpeakerEdit edit, TtsRoleProfile role) async {
    edits.add(edit);
    await save(role);
  }

  @override
  Future<void> save(TtsRoleProfile role) async {
    actors[role.name] = role;
    notifyListeners();
  }

  @override
  Future<void> remember(
    Iterable<TtsRoleProfile> roles, {
    Map<String, String> aliases = const {},
  }) async {
    for (final role in roles) {
      actors.putIfAbsent(role.name, () => role);
    }
    notifyListeners();
  }
}

Future<void> _turn() => Future<void>.delayed(Duration.zero);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final prefs = Prefs();
  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'aiPrivacy': privacyFixture({AiExtra.narration}),
    });
    await prefs.initPrefs();
    prefs.saveAiProviders([alice]);
    prefs.selectedAiService = alice.id;
  });

  testWidgets(
    'opt-in asks about TTS, shows the selected model and persists per device and engine',
    (tester) async {
      const locale = Locale('zh', 'CN');
      final l = (await tester.runAsync(() => L10n.delegate.load(locale)))!;
      await tester.pumpWidget(
        const MaterialApp(
          locale: locale,
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: Scaffold(body: TtsRoleControl()),
        ),
      );
      await tester.pumpAndSettle();
      expect(prefs.ttsRoleMode('system'), TtsRoleMode.off);
      await tester.tap(find.text(l.ttsRoles));
      await tester.pumpAndSettle();
      expect(find.text(l.ttsRoleQuestion), findsOneWidget);
      await tester.tap(find.text(l.ttsRoleAssisted));
      await tester.pumpAndSettle();
      expect(find.textContaining(alice.model), findsOneWidget);
      await tester.tap(find.text(l.commonCancel));
      await tester.pumpAndSettle();
      expect(prefs.ttsRoleMode('system'), TtsRoleMode.off);
      await tester.tap(find.text(l.ttsRoles));
      await tester.pumpAndSettle();
      await tester.tap(find.text(l.ttsRoleDirect));
      await tester.tap(find.text(l.commonConfirm));
      await tester.pumpAndSettle();
      await prefs.initPrefs();
      expect(prefs.ttsRoleMode('system'), TtsRoleMode.direct);
      expect(prefs.ttsRoleMode('openai'), TtsRoleMode.off);
      expect(
        await prefs.buildPrefsBackupMap(),
        isNot(contains('ttsRoleModes')),
      );
      await prefs.saveAiPrivacy({});
      await tester.tap(find.text(l.ttsRoles));
      await tester.pumpAndSettle();
      await tester.tap(find.text(l.ttsRoleAssisted));
      await tester.pumpAndSettle();
      expect(
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull,
      );
    },
  );

  testWidgets(
    'manage names, merge, search by alias, split, and cancel without editing the narrator',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      const locale = Locale('zh', 'CN');
      final l = (await tester.runAsync(() => L10n.delegate.load(locale)))!;
      final book = _Book();
      await book.save(
        const TtsRoleProfile('林青', voiceOverride: 'B', promptOverride: '沉稳'),
      );
      await book.save(const TtsRoleProfile('小林', voiceOverride: 'A'));
      await book.save(const TtsRoleProfile('陈虎', voiceOverride: 'N'));
      final provider = _Backend();
      final tts = OnlineTts.withPlayer(
        _Audio.new,
        () async => null,
        () => provider,
      )..roleBook = book;
      addTearDown(tts.dispose);
      await tester.pumpWidget(
        MaterialApp(
          locale: locale,
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: Scaffold(
            body: TtsRoleManager(
              title: '测试书',
              book: book,
              tts: tts,
              pause: tts.pause,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      Finder field(String name) => find.byKey(ValueKey(name));
      Future<void> tap(Finder finder) async {
        await tester.ensureVisible(finder);
        await tester.pumpAndSettle();
        await tester.tap(finder);
        await tester.pumpAndSettle();
      }

      expect(field('aliases-narrator'), findsNothing);
      await tap(field('aliases-林青'));
      await tester.enterText(field('alias-input'), '林医生');
      await tap(find.byTooltip(l.ttsAliasAdd));
      await tap(field('merge-小林'));
      await tap(find.text(l.commonCancel));
      expect(book.changes, isEmpty);
      await tap(field('aliases-林青'));
      await tap(field('merge-小林'));
      await tester.enterText(field('alias-input'), '林医生');
      await tap(find.text(l.commonSave));
      expect(book.changes.single.$1, '林青');
      expect(book.changes.single.$2, {'小林', '林医生'});
      expect(book.changes.single.$3, isEmpty);
      expect(field('role-小林'), findsNothing);
      await tester.enterText(find.byType(TextField), '林医生');
      await tester.pumpAndSettle();
      expect(field('role-陈虎'), findsNothing);
      expect(field('role-林青'), findsOneWidget);
      await tap(field('aliases-林青'));
      expect(field('alias-林医生'), findsOneWidget);
      await tap(
        find.descendant(
          of: field('alias-小林'),
          matching: find.byTooltip(l.ttsAliasSplit),
        ),
      );
      await tap(find.text(l.commonSave));
      expect(book.changes.last.$3, {'小林'});
      expect(book.actors['林青']!.voice, 'B');
      expect(book.actors['林青']!.prompt, '沉稳');
      expect(provider.sent, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'add, audition, cancel, edit and reset a role on a small screen',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      const locale = Locale('zh', 'CN');
      final l = (await tester.runAsync(() => L10n.delegate.load(locale)))!;
      final book = _Book();
      final provider = _Backend();
      final players = <_Audio>[];
      final tts = OnlineTts.withPlayer(
        () {
          final player = _Audio();
          players.add(player);
          return player;
        },
        () async => null,
        () => provider,
      )..roleBook = book;
      addTearDown(tts.dispose);
      await tester.pumpWidget(
        MaterialApp(
          locale: locale,
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: Scaffold(
            body: TtsRoleManager(
              title: '示例',
              book: book,
              tts: tts,
              pause: tts.pause,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      Finder field(String name) => find.byKey(ValueKey(name));
      Future<void> tap(Finder finder) async {
        await tester.ensureVisible(finder);
        await tester.tap(finder);
        await tester.pumpAndSettle();
        // A cancelled native playback stream may complete in the root zone.
        await tester.runAsync(_turn);
        await tester.pumpAndSettle();
      }

      expect(find.text(l.ttsRoleNarrator), findsOneWidget);
      await tap(find.byTooltip(l.ttsRoleAdd));
      await tester.enterText(field('role-name'), '林');
      await tester.pumpAndSettle();
      await tap(field('role-voice'));
      await tap(field('voice-B'));
      await tester.enterText(field('role-prompt'), '有一点惊喜');
      await tester.pumpAndSettle();
      await tap(field('role-preview'));
      expect(provider.previews, [true]);
      expect(provider.sent.single.text, l.ttsRoleSample);
      expect(provider.sent.single.prompt, '有一点惊喜');
      expect(provider.sent.single.voice, 'B');
      expect(book.actors, isEmpty);
      provider.finish(0);
      await tester.pumpAndSettle();
      expect(players.single.played, [0]);
      expect(
        tester.widget<TextField>(field('role-name')).controller!.text,
        '林',
      );
      await tap(find.text(l.commonSave));
      expect(find.text(l.commonInputCannotBeEmpty), findsNothing);
      expect(find.text(l.commonError), findsNothing);
      expect(book.actors.keys, ['林']);
      expect(players.single.events.isClosed, isTrue);
      expect(book.actors['林']!.voice, 'B');
      expect(book.actors['林']!.prompt, '有一点惊喜');
      await tap(field('role-林'));
      await tester.enterText(field('role-prompt'), '未保存');
      await tap(field('role-preview'));
      await tap(find.text(l.commonCancel));
      provider.finish(1);
      await tester.pumpAndSettle();
      expect(players.last.played, isEmpty);
      expect(book.actors['林']!.prompt, '有一点惊喜');
      await tap(field('role-林'));
      expect(find.text('有一点惊喜'), findsOneWidget);
      await tester.enterText(field('role-prompt'), '低沉');
      await tap(find.text(l.commonSave));
      expect(book.actors['林']!.prompt, '低沉');
      await tap(field('role-林'));
      await tap(find.text(l.commonReset));
      await tap(find.text(l.commonSave));
      expect(book.actors['林']!.customized, isFalse);
      expect(tester.takeException(), isNull);
    },
  );

  test('audition uses a separate output, resuming discards late samples, saved edits invalidate prefetched speech', () async {
    final book = _Book();
    await book.save(const TtsRoleProfile('林', voiceOverride: 'A'));
    await prefs.saveTtsRoleMode('doubao', TtsRoleMode.direct);
    final provider = _Backend();
    final players = <_Audio>[];
    final tts =
        OnlineTts.withPlayer(
            () {
              final player = _Audio();
              players.add(player);
              return player;
            },
            () async => null,
            () => provider,
          )
          ..roleBook = book
          ..narrationBookKey = book.bookKey;
    addTearDown(tts.dispose);
    const text = '林：“这是正文。”';
    var advanced = 0;
    await tts.init(() async => text, () async {
      advanced++;
      return '';
    }, () async => '');
    final play = tts.speak();
    await _turn();
    expect(provider.sent.map((p) => p.voice), ['N', 'A']);
    provider.finish(0);
    await _turn();
    await tts.pause();
    final preview = tts.previewRole(
      const TtsRolePart('例句', voice: 'B', prompt: '轻快'),
    );
    await _turn();
    expect(provider.previews, [false, false, true]);
    expect(players, hasLength(2));
    expect(players.first.events.isClosed, isFalse);
    expect(tts.currentVoiceText, text);
    await tts.resume();
    provider.finish(2);
    await preview;
    expect(players[1].played, isEmpty);
    expect(players[1].events.isClosed, isTrue);
    await tts.pause();
    await book.save(
      const TtsRoleProfile('林', voiceOverride: 'B', promptOverride: '轻快'),
    );
    await tts.changeRoles();
    expect(tts.ttsStateNotifier.value, TtsStateEnum.paused);
    provider.finish(1);
    await play;
    expect(advanced, 0);
    expect(players.first.played, [0]);
    final resuming = tts.resume();
    await _turn();
    expect(provider.sent.last.voice, 'B');
    expect(provider.sent.last.prompt, '轻快');
    provider.finish(3);
    provider.finish(4);
    await _turn();
    players.last.events.add(null);
    await _turn();
    players.last.events.add(null);
    await resuming;
    expect(players.last.played, [3, 4]);
    expect(advanced, 1);
  });

  test('direct mode keeps verbatim text and a stable local cast across quotes and sentence breaks', () async {
    await prefs.saveAiPrivacy({});
    final session = TtsRoleSession(
      mode: TtsRoleMode.direct,
      cast: TtsCast('N', _voices),
      preview: () async => ['明天见。”', '杨：“好。”', '林：“好。”'],
      onFallback: () => fail('unexpected fallback'),
    );
    final voices = <List<String?>>[];
    for (final line in ['林说：“好。', '明天见。”', '杨：“好。”', '林：“好。”']) {
      final result = (await session.take(line, () => true))!;
      expect(result.parts.map((p) => p.text).join(), line);
      voices.add(result.parts.map((p) => p.voice).toList());
    }
    expect(voices, [
      ['N', 'A'],
      ['A'],
      ['N', 'B'],
      ['N', 'A'],
    ]);
  });

  test('correcting mid-quote discards later predictions and resumes with the selected character', () async {
    final cast = TtsCast('N', _voices);
    var preview = ['再等等。', '他会来的。”', '屋里静了下来。'];
    final session = TtsRoleSession(
      mode: TtsRoleMode.direct,
      cast: cast,
      preview: () async => preview,
      onFallback: () => fail('unexpected fallback'),
    );
    await session.take('林：“先别走。', () => true);
    final middle = await session.take('再等等。', () => true);
    expect(middle!.parts.single.speaker, '林');
    final corrected = await cast.correct(TtsSpeaking(middle, 0), '杨');
    session.replay(corrected);
    expect(session.upcoming, isNull);
    preview = ['屋里静了下来。'];
    final last = await session.take('他会来的。”', () => true);
    expect(last!.parts.single.speaker, '杨');
    expect(last.parts.single.voice, corrected.parts.single.voice);
    expect(session.upcoming!.parts.single.speaker, narratorRole);
  });

  test('switching text models cannot redirect the current narration', () async {
    prefs.saveAiProviders([alice, bob]);
    final hosts = <String>[];
    var fallback = 0;
    final cast = TtsCast('N', _voices);
    final session = TtsRoleSession(
      mode: TtsRoleMode.assisted,
      cast: cast,
      preview: () async => [],
      onFallback: () => fallback++,
    );
    await http.runWithClient(
      () async {
        final first = await session.take('“你好。”', () => true);
        prefs.selectedAiService = bob.id;
        session.replay(await cast.correct(TtsSpeaking(first!, 0), '新角色'));
        final line = await session.take('“再见。”', () => true);
        expect(line!.text, '“再见。”');
        expect(hosts, ['alpha.invalid']);
        expect(fallback, 1);
      },
      () => MockClient((req) async {
        hosts.add(req.url.host);
        return answer(
          jsonEncode({
            'cast': _cast,
            'speakers': ['林'],
          }),
        );
      }),
    );
  });

  test('system speech switches voices serially without book sharing', () async {
    await prefs.saveAiPrivacy({});
    await prefs.saveTtsRoleMode('system', TtsRoleMode.direct);
    prefs.setTtsVoiceModel('system', 'N');
    const channel = MethodChannel('flutter_tts');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final order = <(String, String)>[];
    final gates = <Completer<int>>[];
    var voice = '';
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'getVoices') {
        return [
          for (final v in _voices) {'name': v.shortName, 'locale': v.locale},
        ];
      }
      if (call.method == 'setVoice') voice = call.arguments['name'];
      if (call.method == 'speak') {
        final String text = Platform.isAndroid
            ? call.arguments['text']
            : call.arguments;
        order.add((voice, text));
        final gate = Completer<int>();
        gates.add(gate);
        return gate.future;
      }
      return 1;
    });
    final tts = SystemTts();
    addTearDown(() async {
      await tts.stop();
      messenger.setMockMethodCallHandler(channel, null);
    });
    var advanced = 0;
    await tts.init(() async => '林：“你好。”杨：“再见。”', () async {
      advanced++;
      return '';
    }, () async => '');
    final play = tts.speak();
    for (var i = 0; i < 4; i++) {
      await _turn();
      expect(gates.length, i + 1);
      expect(advanced, 0);
      gates[i].complete(1);
    }
    await play;
    expect(order, [('N', '林：'), ('A', '“你好。”'), ('N', '杨：'), ('B', '“再见。”')]);
    expect(advanced, 1);
    // Audition through the platform channel while the reader is paused.
    final reading = tts.speak(content: '暂停在这里。');
    await _turn();
    await tts.pause();
    gates.last.complete(0);
    await reading;
    final sample = tts.previewRole(
      const TtsRolePart('例句', voice: 'B', prompt: '不会作为正文朗读'),
    );
    await _turn();
    expect(order.last, ('B', '例句'));
    gates.last.complete(1);
    await sample;
    expect(tts.ttsStateNotifier.value, TtsStateEnum.paused);
    expect(tts.currentVoiceText, '暂停在这里。');
    expect(tts.backend.getSelectedVoice(), 'N');
    final resume = tts.resume();
    await _turn();
    expect(order.last, ('N', '暂停在这里。'));
    gates.last.complete(1);
    await resume;
    expect(advanced, 2);
  }, skip: Platform.isLinux);

  test(
    'a role prompt cannot leave the book without narration permission',
    () async {
      await prefs.saveAiPrivacy({});
      final provider = _Backend();
      final tts = OnlineTts.withPlayer(
        _Audio.new,
        () async => null,
        () => provider,
      )..narrationBookKey = 'book';
      addTearDown(tts.dispose);
      await expectLater(
        tts.previewRole(
          const TtsRolePart('例句', voice: 'B', prompt: '来自这本书的声音提示'),
        ),
        throwsA(isA<AiPrivacyDenied>()),
      );
      expect(provider.sent, isEmpty);
    },
  );

  test('role preview reads at most seven more sentences without consuming or crossing a section', () async {
    final buffer = TtsTextBuffer(
      autoNext: () => true,
      background: () => true,
      load: (_) async => (
        sentences: [
          for (var i = 0; i < 12; i++)
            TtsSentence(text: '$i', cfi: 'cfi$i', startsSection: i == 8),
        ],
        complete: true,
      ),
      restore: (_) async => true,
    );
    await buffer.move(() async => 'start');
    expect(await buffer.rolePreview(), ['0', '1', '2', '3', '4', '5', '6']);
    for (var i = 0; i < 6; i++) {
      expect(await buffer.next(() async => 'bad'), '$i');
    }
    expect(await buffer.rolePreview(), ['6', '7']);
  });

  test('speaker follows audible clips, editing drops old synthesis and replays before the next model call', () async {
    await prefs.saveTtsRoleMode('doubao', TtsRoleMode.assisted);
    final players = <_Audio>[];
    final provider = _Backend();
    final book = _Book();
    const first = '林：“原句。”';
    const second = '“随后。”';
    final prompts = <Map>[];
    var cursor = 0;
    final tts =
        OnlineTts.withPlayer(
            () {
              players.add(_Audio());
              return players.last;
            },
            () async => fail('single-voice prefetch'),
            () => provider,
          )
          ..roleBook = book
          ..narrationBookKey = book.bookKey
          ..onRoleFallback = () => fail('unexpected fallback');
    tts.rolePositions = () => cursor == 0 ? ['p1', 'p2'] : ['p2'];
    tts.rolePreview = () async => cursor == 0 ? [second] : [];
    await tts.init(
      () async => first,
      () async => ++cursor == 1 ? second : '',
      () async => '',
    );
    await http.runWithClient(
      () async {
        final play = tts.speak();
        await _turn();
        expect(provider.sent, hasLength(3));
        provider.finish(1);
        await _turn();
        expect(tts.currentSpeaker.value, isNull);
        provider.finish(0);
        await _turn();
        expect(tts.currentSpeaker.value!.part.speaker, narratorRole);
        players.first.events.add(null);
        await _turn();
        final turn = tts.currentSpeaker.value!;
        expect(turn.part.speaker, '林');
        expect(turn.part.text, '“原句。”');
        expect(players.first.played, [0, 1]);
        await tts.pause();
        expect(await tts.correctSpeaker(turn, '杨'), isTrue);
        expect(await tts.correctSpeaker(turn, '林'), isFalse);
        expect(book.edits.single.speaker, '杨');
        expect(book.edits.single.location, isNotNull);
        final replay = tts.resume();
        await _turn();
        expect(prompts, hasLength(1));
        expect(cursor, 0);
        expect(provider.sent.skip(3).map((p) => p.voice), ['N', 'B']);
        expect(provider.sent.skip(3).map((p) => p.text).join(), first);
        provider.finish(2); // late prefetch from the first interpretation
        provider.finish(4);
        provider.finish(3);
        await _turn();
        expect(players.last.played, [3]);
        expect(tts.currentSpeaker.value!.part.speaker, narratorRole);
        players.last.events.add(null);
        await _turn();
        expect(tts.currentSpeaker.value!.part.speaker, '杨');
        expect(prompts, hasLength(1));
        players.last.events.add(null);
        await _turn();
        expect(cursor, 1);
        expect(prompts, hasLength(2));
        expect(prompts.last['previousSpeakers'], [narratorRole, '杨']);
        expect(prompts.last['corrections'].single['speaker'], '杨');
        expect(prompts.last['parts'], [second]);
        expect(prompts.last.toString(), isNot(contains('原句')));
        expect(provider.sent.last.speaker, '林');
        provider.finish(5);
        await _turn();
        expect(tts.currentSpeaker.value!.part.speaker, '林');
        expect(players.last.played, [3, 4, 5]);
        players.last.events.add(null);
        await Future.wait([play, replay]);
        expect(tts.currentSpeaker.value, isNull);
      },
      () => MockClient((req) async {
        final body = jsonDecode(utf8.decode(req.bodyBytes));
        prompts.add(jsonDecode(body['messages'].last['content']));
        return answer(
          jsonEncode({
            'cast': _cast,
            'speakers': prompts.length == 1 ? [narratorRole, '林', '杨'] : ['林'],
          }),
        );
      }),
    );
  });

  test('the configured model labels once, then concurrent clips play in order, including identical lines', () async {
    await prefs.saveTtsRoleMode('doubao', TtsRoleMode.assisted);
    final audio = _Audio();
    final provider = _Backend();
    final first = '林：“嗯。”杨：“嗯。”';
    final second = '“嗯。”';
    final requests = <http.Request>[];
    final tts = OnlineTts.withPlayer(
      () => audio,
      () async => fail('single-voice prefetch'),
      () => provider,
    )..rolePreview = () async => [second];
    var cursor = 0;
    var failed = false;
    tts.onRoleFallback = () => failed = true;
    await tts.init(
      () async => first,
      () async => ++cursor == 1 ? second : '',
      () async => '',
    );
    await http.runWithClient(
      () async {
        final play = tts.speak();
        await _turn();
        expect(requests.single.url.host, 'alpha.invalid');
        final body = jsonDecode(utf8.decode(requests.single.bodyBytes));
        expect(body['model'], alice.model);
        expect(body['tools'], isNull);
        final payload = jsonDecode(body['messages'].last['content']);
        expect(payload['parts'], ['林：', '“嗯。”', '杨：', '“嗯。”', '“嗯。”']);
        expect(failed, isFalse);
        expect(provider.sent, hasLength(3));
        provider.finish(2);
        provider.finish(1);
        await _turn();
        expect(audio.played, isEmpty);
        provider.finish(0);
        await _turn();
        expect(audio.played, [0]);
        await tts.pause();
        audio.events.add(null);
        await _turn();
        expect(audio.played, [0]);
        expect(provider.sent, hasLength(3));
        await tts.resume();
        await _turn();
        expect(provider.sent, hasLength(4));
        provider.finish(3);
        audio.events.add(null);
        await _turn();
        expect(provider.sent, hasLength(5));
        provider.finish(4);
        expect(provider.sent.map((p) => p.voice), ['N', 'A', 'N', 'B', 'A']);
        expect(provider.sent.map((p) => p.prompt), [
          '',
          '轻快活泼',
          '',
          '低沉平和',
          '轻快活泼',
        ]);
        expect(provider.sent[1].pitch, 1.15);
        expect(provider.sent[3].rate, .9);
        expect(provider.sent.map((p) => p.text).join(), first + second);
        for (final i in [2, 3, 4]) {
          expect(cursor, i < 4 ? 0 : 1);
          audio.events.add(null);
          await _turn();
        }
        await play;
        expect(audio.played, [0, 1, 2, 3, 4]);
        expect(cursor, 2);
        expect(requests, hasLength(1));
      },
      () => MockClient((req) async {
        requests.add(req);
        return answer(
          jsonEncode({
            'cast': _cast,
            'speakers': ['narrator', '林', 'narrator', '杨', '林'],
          }),
        );
      }),
    );
  });

  test('invalid speaker count falls back without speaking generated text or repeating failed calls', () async {
    var sent = 0, failures = 0;
    final session = TtsRoleSession(
      mode: TtsRoleMode.assisted,
      cast: TtsCast('N', _voices),
      preview: () async => [],
      onFallback: () => failures++,
    );
    await http.runWithClient(
      () async {
        for (final line in ['林：“在吗？”', '杨：“在。”']) {
          final result = (await session.take(line, () => true))!;
          expect(result.parts.map((p) => p.text).join(), line);
          expect(result.parts.last.prompt, isEmpty);
        }
      },
      () => MockClient((req) async {
        sent++;
        return answer('{"speakers":["invented text"]}');
      }),
    );
    expect((sent, failures), (1, 1));
  });

  test('narration uses the original book permission for both model and audio, even after regrant', () async {
    final key = privacyBookKey(1, DateTime(2024));
    final other = privacyBookKey(2, DateTime(2024));
    await prefs.saveAiBookRule(
      AiData.bookText,
      AiBookRule(onlyListed: true, whitelist: {key}, uses: {AiExtra.narration}),
    );
    var calls = 0;
    TtsRoleSession session(String book) => TtsRoleSession(
      mode: TtsRoleMode.assisted,
      bookKey: book,
      cast: TtsCast('N', _voices),
      preview: () async => ['next'],
      onFallback: () => fail('Unexpected fallback'),
    );
    final allowed = session(key);
    await http.runWithClient(
      () async {
        await expectLater(
          session(other).take('secret', () => true),
          throwsA(isA<AiPrivacyDenied>()),
        );
        expect(calls, 0);
        expect((await allowed.take('first', () => true))!.text, 'first');
        expect(calls, 1);
        final provider = OpenAiTtsProvider();
        expect(
          () => provider.checkNarrationAccess(false, null, other),
          throwsA(isA<AiPrivacyDenied>()),
        );
        provider.checkNarrationAccess(false, null, key);
        await prefs.saveAiBookRule(AiData.bookText, const AiBookRule.basic());
        await expectLater(
          session(key).take('secret', () => true),
          throwsA(isA<AiPrivacyDenied>()),
        );
        expect(
          () => provider.checkNarrationAccess(false, null, key),
          throwsA(isA<AiPrivacyDenied>()),
        );
        await prefs.saveAiBookRule(
          AiData.bookText,
          AiBookRule(uses: {AiExtra.narration}),
        );
        await expectLater(
          allowed.take('next', () => true),
          throwsA(isA<AiPrivacyDenied>()),
        );
        expect(calls, 1);
      },
      () => MockClient((req) async {
        calls++;
        expect(req.body, isNot(contains(key)));
        return answer('{"cast":[],"speakers":["narrator","narrator"]}');
      }),
    );
  });

  test(
    'stopping during model analysis discards the whole batch before TTS',
    () async {
      await prefs.saveTtsRoleMode('doubao', TtsRoleMode.assisted);
      final audio = _Audio();
      final provider = _Backend();
      final tts = OnlineTts.withPlayer(
        () => audio,
        () async => '',
        () => provider,
      );
      final reply = Completer<http.Response>();
      var advances = 0;
      await tts.init(() async => '“好！”', () async {
        advances++;
        return '';
      }, () async => '');
      await http.runWithClient(() async {
        final play = tts.speak();
        await _turn();
        expect(tts.analyzingRoles.value, isTrue);
        await tts.stop();
        reply.complete(
          answer(
            jsonEncode({
              'cast': _cast,
              'speakers': ['林'],
            }),
          ),
        );
        await play;
        expect(tts.analyzingRoles.value, isFalse);
        expect(
          (advances, provider.sent.length, audio.played.length),
          (0, 0, 0),
        );
      }, () => MockClient((req) => reply.future));
    },
  );

  test('direct Azure and ElevenLabs send one dialogue request with escaped original turns', () async {
    await prefs.saveOnlineTtsConfig('azure', {
      'key': 'sample',
      'region': 'test',
    });
    final sent = <http.Request>[];
    http.Client client() => MockClient((req) async {
      sent.add(req);
      return http.Response.bytes(
        [1],
        200,
        headers: {'content-type': 'audio/mpeg'},
      );
    });
    final azure = AzureTtsProvider();
    final eleven = CloudTts(
      TtsService.elevenlabs,
      store: _Store(),
      client: client,
    );
    final voices = await eleven.getVoices();
    await http.runWithClient(() async {
      for (final provider in [azure, eleven]) {
        expect(provider.supportsDialogue, isTrue);
        final parts = [
          TtsRolePart('A & <B>', voice: voices.first.shortName),
          TtsRolePart('“回答”', voice: voices.last.shortName),
        ];
        await provider.speak(
          'A & <B>“回答”',
          parts.first.voice,
          1,
          1,
          role: TtsRoleRequest(parts, () => true),
        );
      }
    }, client);
    expect(sent, hasLength(2));
    final xml = utf8.decode(sent.first.bodyBytes);
    expect(xml, contains('A &amp; &lt;B&gt;'));
    expect('<voice '.allMatches(xml), hasLength(2));
    expect(sent.last.url.path, '/v1/text-to-dialogue');
    final body = jsonDecode(utf8.decode(sent.last.bodyBytes));
    expect(body['inputs'], [
      {'text': 'A & <B>', 'voice_id': voices.first.shortName},
      {'text': '“回答”', 'voice_id': voices.last.shortName},
    ]);
  });

  test(
    'voice prompts go in provider instructions, never in spoken input',
    () async {
      await prefs.saveOnlineTtsConfig('openai', {
        'key': 'sample',
        'instructions': 'base',
      });
      final sent = <http.Request>[];
      http.Client client() => MockClient((req) async {
        sent.add(req);
        return http.Response('{"code":0,"data":"AQ=="}', 200);
      });
      final doubao = CloudTts(
        TtsService.doubao,
        store: _Store(),
        client: client,
      );
      final role = TtsRoleRequest(const [
        TtsRolePart('书中原句', prompt: '沉稳轻柔'),
      ], () => true);
      await http.runWithClient(() async {
        for (final provider in [OpenAiTtsProvider(), doubao]) {
          await provider.speak('书中原句', null, 1, 1, role: role);
        }
      }, client);
      final openai = jsonDecode(utf8.decode(sent.first.bodyBytes));
      expect(openai['input'], '书中原句');
      expect(openai['instructions'], contains('base\n沉稳轻柔'));
      final params = jsonDecode(utf8.decode(sent.last.bodyBytes))['req_params'];
      expect(params['text'], '书中原句');
      expect(jsonDecode(params['additions'])['context_texts'], ['沉稳轻柔']);
    },
  );
}
