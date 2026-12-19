import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/models/ai_provider.dart';
import 'package:anx_reader/service/ai/cover_generation.dart';
import 'package:anx_reader/service/book_cover.dart';
import 'package:anx_reader/service/vault/transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;
import 'package:shared_preferences/shared_preferences.dart';

import 'shelf_folders_test.dart' show folderTestDb;

const openAI = AiProvider(
  id: 'chat',
  title: '我的 GPT',
  protocol: AiProtocol.openai,
  url: 'https://api.openai.com/v1/chat/completions',
  model: 'chat-only',
  apiKeys: [AiApiKey(id: 'key1', key: 'key-gpt')],
);
const ark = AiProvider(
  id: 'ark',
  title: '豆包',
  protocol: AiProtocol.openai,
  url: 'https://ark.cn-beijing.volces.com/api/v3/responses',
  model: 'text-only',
  apiKeys: [AiApiKey(id: 'keyA', key: 'key-ark')],
);
Uint8List coverPng([int red = 122]) => img.encodePng(
  img.Image(width: 20, height: 30)..setPixelRgb(0, 0, red, 22, 35),
);
http.Response artwork() => http.Response(
  jsonEncode({
    'data': [
      {'b64_json': base64Encode(coverPng())},
    ],
  }),
  200,
);
final _failure = throwsA(isA<CoverError>());
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await Prefs().initPrefs();
  });

  test('model discovery is opt-in and restricted to image candidates on the exact account', () async {
    for (final account in [ark, openAI]) {
      final service = CoverDestination.choices([account], account.id).first;
      final calls = <http.Request>[];
      final lookup = CoverGeneration(
        service,
        transport: MockClient((r) async {
          calls.add(r);
          return http.Response(
            jsonEncode({
              'data': [
                {'id': 'chat-model'},
                {
                  'id': 'vision-input',
                  'task_type': ['VisualQuestionAnswering'],
                },
                {
                  'id': 'other-artist',
                  'domain': 'ImageGeneration',
                  'task_type': ['TextToImage'],
                },
                {'id': service.models[1]},
                {'id': service.models.first},
                {'id': service.models.first},
                {
                  'id': 'edit-only',
                  'task_type': ['ImageToImage'],
                  'domain': 'ImageGeneration',
                },
              ],
            }),
            200,
          );
        }),
      );
      final models = await lookup.availableModels(
        temporaryKey: '',
        active: () => true,
      );
      expect(models, [...service.models.take(2), 'other-artist']);
      expect(calls.single.method, 'GET');
      expect(calls.single.body, isEmpty);
      expect(
        calls.single.url.toString(),
        account == ark
            ? 'https://ark.cn-beijing.volces.com/api/v3/models'
            : 'https://api.openai.com/v1/models',
      );
      expect(
        calls.single.headers['Authorization'],
        'Bearer ${account.currentApiKey}',
      );
      expect(calls.single.followRedirects, isFalse);
    }
  });

  test('one selected image request, exact destination, no hidden book fields or chat format', () async {
    for (final account in [openAI, ark]) {
      final target = CoverDestination.choices([openAI, ark], account.id).first;
      final isArk = account == ark;
      expect(target.account, account);
      expect(
        target.models.first,
        startsWith(isArk ? 'doubao-seedream-' : 'gpt-image-'),
      );
      final requests = <http.Request>[];
      final job = CoverGeneration(
        target,
        transport: MockClient((r) async {
          requests.add(r);
          return artwork();
        }),
      );
      final cover = await job.generate(
        prompt: '只传这段提示词',
        model: target.models.first,
        active: () => true,
      );
      expect(img.decodePng(cover.png)!.getPixel(0, 0).r, 122);
      final request = requests.single;
      expect(request.method, 'POST');
      expect(
        request.url.toString(),
        isArk
            ? 'https://ark.cn-beijing.volces.com/api/v3/images/generations'
            : 'https://api.openai.com/v1/images/generations',
      );
      expect(
        request.headers['authorization'],
        'Bearer ${account.currentApiKey}',
      );
      expect(request.followRedirects, isFalse);
      expect(jsonDecode(utf8.decode(request.bodyBytes)), {
        'model': target.models.first,
        'prompt': '只传这段提示词',
        'size': isArk ? '1664x2496' : '1024x1536',
        if (isArk) ...{
          'response_format': 'b64_json',
          'sequential_image_generation': 'disabled',
        } else
          'n': 1,
      });
      expect(account.model, endsWith('-only'));
      await expectLater(
        job.generate(
          prompt: '再次生成',
          model: target.models.first,
          active: () => true,
        ),
        _failure,
      );
      expect(requests, hasLength(1));
    }
  });

  test('service choice respects enabled account, endpoint and custom model, not name or disabled keys', () {
    final custom = openAI.copyWith(
      id: 'custom',
      title: 'OpenAI',
      url: 'https://gateway.example.org/tenant/v1/images/generations',
      model: 'my-art-model',
    );
    final list = CoverDestination.choices([
      custom,
      ark.copyWith(enabled: false),
      openAI.copyWith(id: 'plain', url: 'http://local.example.org/v1'),
      openAI.copyWith(id: 'bad', url: 'https://api.openai.com/v1?token=test'),
      openAI.copyWith(
        id: 'built-in',
        isBuiltin: true,
        url: 'https://api.deepseek.com/v1/chat/completions',
      ),
      openAI.copyWith(id: 'off', apiKeys: []),
    ], 'custom');
    expect(list.map((d) => d.account?.id), ['custom', null, null]);
    expect(list.first.endpoint.toString(), custom.url);
    expect(list.first.models.first, custom.model);
    expect(
      list.first.recipient('next-image', 'not-used').currentApiKey,
      'key-gpt',
    );
    expect(
      list.last.recipient('ep-my-model', 'temporary').currentApiKey,
      'temporary',
    );
    expect(list.last.seedream, isTrue);
    expect(
      CoverDestination.choices([
        openAI,
        openAI,
      ], 'chat').every((d) => d.account == null),
      isTrue,
    );
  });

  test('invalid authorization, cancellation and malformed or URL-only responses fail closed', () async {
    final target = CoverDestination.choices([], '').first;
    int calls = 0;
    Future<PreparedCover> run(
      http.Response response, {
      String key = 'ephemeral',
      bool active = true,
    }) =>
        CoverGeneration(
          target,
          transport: MockClient((r) async {
            calls++;
            return response;
          }),
        ).generate(
          prompt: 'draw',
          model: target.models.first,
          temporaryKey: key,
          active: () => active,
        );
    await expectLater(run(artwork(), key: ''), _failure);
    await expectLater(run(artwork(), key: 'wrong\r\nkey'), _failure);
    await expectLater(run(artwork(), active: false), _failure);
    expect(calls, 0);
    for (final response in [
      http.Response('private request echo', 401),
      http.Response('private request echo', 429),
      http.Response(
        '',
        307,
        headers: {'location': 'https://elsewhere.invalid'},
      ),
      http.Response('{"data":[{"url":"https://elsewhere.invalid"}]}', 200),
      http.Response('{"data":[{"b64_json":"bm90LWFuLWltYWdl"}]}', 200),
      http.Response('private request echo', 200),
    ]) {
      calls = 0;
      await expectLater(
        run(response),
        throwsA(
          isA<CoverError>().having(
            (e) => e.message,
            'message',
            isNot(contains('private request echo')),
          ),
        ),
      );
      expect(calls, 1);
    }
  });

  test(
    'late completion does not publish an image or start another generation',
    () async {
      final waiting = Completer<http.Response>();
      final started = Completer<void>();
      final target = CoverDestination.choices([openAI], openAI.id).first;
      var calls = 0;
      final job = CoverGeneration(
        target,
        transport: MockClient((r) async {
          calls++;
          started.complete();
          return waiting.future;
        }),
      );
      final failure = expectLater(
        job.generate(
          prompt: 'art',
          model: target.models.first,
          active: () => true,
        ),
        _failure,
      );
      await started.future;
      job.close();
      waiting.complete(artwork());
      await failure;
      expect(calls, 1);
    },
  );

  test('publish exactly the preview once, guard replaced file/deletion, preserve shared artwork and progress', () async {
    final db = await folderTestDb();
    final home = await Directory.systemTemp.createTemp('anx-art-');
    addTearDown(() => home.delete(recursive: true));
    final covers = await Directory('${home.path}/cover').create();
    final old = await File('${covers.path}/1.png').writeAsBytes(coverPng(8));
    final chosen = await File('${home.path}/chosen.png')
        .writeAsBytes(coverPng(77));
    final prepared = await PreparedCover.fromFile(chosen);
    await chosen.writeAsBytes(coverPng(28));
    await db.update('tb_books', {'cover_path': 'cover/1.png'}, where: 'id=2');
    Future<String> commit(int id, String previous) => prepared.apply(
      db,
      covers,
      bookId: id,
      filePath: 'file/$id.epub',
      previous: previous,
    );
    Future<Map<String, Object?>> row() async =>
        (await db.query('tb_books', where: 'id=1')).single;
    final before = await row();
    final path = await commit(1, 'cover/1.png');
    expect(await row(), {...before, 'cover_path': path});
    expect(await old.exists(), isTrue);
    final bytes = await File('${home.path}/$path').readAsBytes();
    expect(bytes, prepared.png);
    expect(img.decodePng(bytes)!.getPixel(0, 0).r, 77);
    await expectLater(commit(1, 'cover/1.png'), throwsA(isA<VaultFailure>()));
    await db.update('tb_books', {'file_path': 'file/new.epub'}, where: 'id=1');
    await expectLater(commit(1, path), throwsA(isA<VaultFailure>()));
    await expectLater(commit(3, 'cover/3.png'), throwsA(isA<VaultFailure>()));
    expect((await row())['cover_path'], path);
    expect(await covers.list().length, 2);
    await commit(2, 'cover/1.png');
    expect(await old.exists(), isFalse);
    await expectLater(PreparedCover.fromBytes(Uint8List(0)), _failure);
    await expectLater(
      PreparedCover.fromBytes(Uint8List.fromList([137, 80, 78, 71])),
      _failure,
    );
  });
}
