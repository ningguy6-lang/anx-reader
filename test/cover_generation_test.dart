import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/models/ai_provider.dart';
import 'package:anx_reader/providers/ai_providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:anx_reader/service/ai/cover_generation.dart';
import 'package:anx_reader/service/ai/cover_options.dart';
import 'package:anx_reader/service/ai/ai_services.dart';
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
String imageEvent(String type, int red) {
  final payload = jsonEncode({
    'type': 'image_generation.$type',
    'b64_json': base64Encode(coverPng(red)),
  });
  return 'event: image_generation.$type\r\ndata: $payload\r\n\r\n';
}

final _failure = throwsA(isA<CoverError>());
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'aiPrivacy': ['readingInfo'],
    });
    await Prefs().initPrefs();
  });

  test('optional compression, format, partial count and size are validated independently', () {
    expect(
      const CoverOptions(
        outputFormat: 'png',
        outputCompression: 10,
      ).fields('1024x1536'),
      {'size': '1024x1536', 'output_format': 'png'},
    );
    expect(
      const CoverOptions(
        outputFormat: 'jpeg',
        outputCompression: 0,
        size: 'auto',
        quality: 'high',
      ).fields('1024x1536'),
      {
        'size': 'auto',
        'output_format': 'jpeg',
        'output_compression': 0,
        'quality': 'high',
      },
    );
    for (final options in const [
      CoverOptions(size: '99999x1536'),
      CoverOptions(size: '500x-50'),
      CoverOptions(partialImages: 4),
      CoverOptions(quality: 'junk'),
      CoverOptions(outputFormat: 'webp', outputCompression: 101),
    ]) {
      expect(() => options.fields('1024x1536'), _failure);
    }
  });

  test('custom gateway sends one WebP request, accepts split SSE frames, only returns final pixels', () async {
    final partials = <PreparedCover>[];
    final sent = <Map>[];
    final p = openAI.copyWith(
      url: 'https://proxy.invalid:8080/team/v1/chat/completions',
    );
    final job = CoverGeneration(
      CoverDestination(p),
      transport: MockClient.streaming((request, body) async {
        expect(
          request.url.toString(),
          'https://proxy.invalid:8080/team/v1/images/generations',
        );
        expect(request.followRedirects, false);
        expect(request.headers['Accept'], contains('text/event-stream'));
        sent.add(jsonDecode(utf8.decode(await body.toBytes())));
        final bytes = utf8.encode(
          ': heartbeat\r\n\r\n${imageEvent('partial_image', 14)}${imageEvent('completed', 78)}data: [DONE]\n\n',
        );
        return http.StreamedResponse(
          Stream.fromIterable(bytes.map((b) => [b])),
          200,
          headers: {'content-type': 'text/event-stream; charset=utf-8'},
        );
      }),
    );
    final result = await job.generate(
      prompt: '书名：东风',
      model: 'example-image-model',
      options: const CoverOptions(
        outputFormat: 'webp',
        outputCompression: 85,
        partialImages: 2,
        genre: '水墨风',
        summary: '孤城',
        renderText: false,
      ),
      active: () => true,
      onPartialImage: partials.add,
    );
    final body = sent.single;
    expect(body['model'], 'example-image-model');
    expect(body['size'], '1024x1536');
    expect(body['output_format'], 'webp');
    expect(body['output_compression'], 85);
    expect(body['stream'], true);
    expect(body['partial_images'], 2);
    expect(body['response_format'], isNull);
    expect(
      body['prompt'],
      allOf(contains('水墨风'), contains('孤城'), contains('不要出现文字')),
    );
    expect(img.decodePng(partials.single.png)!.getPixel(0, 0).r, 14);
    expect(img.decodePng(result.png)!.getPixel(0, 0).r, 78);
  });

  test('stream interrupted, cancelled or rejected cannot promote a partial frame or retry', () async {
    for (final stop in ['truncated', 'cancelled', 'error']) {
      var calls = 0;
      var count = 0;
      final end = switch (stop) {
        'cancelled' => imageEvent('completed', 90),
        'error' => 'data: {"type":"error","message":"rejected key-gpt"}\n\n',
        _ => 'data: [DONE]\n\n',
      };
      final job = CoverGeneration(
        CoverDestination(openAI),
        transport: MockClient((r) async {
          calls++;
          return http.Response(
            imageEvent('partial_image', 21) + end,
            200,
            headers: {'content-type': 'text/event-stream'},
          );
        }),
      );
      await expectLater(
        job.generate(
          prompt: 'draw',
          model: 'alias',
          active: () => true,
          options: const CoverOptions(partialImages: 1),
          onPartialImage: (_) {
            count++;
            if (stop == 'cancelled') job.close();
          },
        ),
        throwsA(
          isA<CoverError>().having(
            (e) => e.message,
            'safe error',
            isNot(contains('key-gpt')),
          ),
        ),
      );
      expect(count, 1);
      expect(calls, 1);
    }
  });

  test('a non-streaming gateway may return the final JSON directly', () async {
    final job = CoverGeneration(
      CoverDestination(openAI),
      transport: MockClient((_) async => artwork()),
    );
    final result = await job.generate(
      prompt: 'art',
      model: 'selected',
      active: () => true,
      options: const CoverOptions(partialImages: 1),
      onPartialImage: (_) => fail('unexpected preview'),
    );
    expect(result.png, isNotEmpty);
  });
  test(
    'one explicit image default survives restart independently of chat',
    () async {
      Prefs().saveAiProviders([openAI, ark]);
      Prefs().selectedAiService = openAI.id;
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final registry = container.read(aiProvidersProvider.notifier);
      expect(registry.getDefaultImageModel(), isNull);
      const selected = (account: ark, model: 'opaque-artist-v7');
      expect(await registry.setDefaultImageModel(selected), isTrue);
      expect(registry.getDefaultImageModel(), selected);
      expect(registry.getSelectedProvider(), openAI);
      expect(ark.model, 'text-only');
      final fresh = ProviderContainer();
      addTearDown(fresh.dispose);
      final restarted = fresh.read(aiProvidersProvider.notifier);
      expect(restarted.getDefaultImageModel(), selected);
      restarted.toggleProvider(ark.id, false);
      expect(restarted.getDefaultImageModel(), isNull);
      expect(await restarted.setDefaultImageModel(selected), isFalse);
      restarted.toggleProvider(ark.id, true);
      expect(restarted.getDefaultImageModel(), selected);
      await restarted.deleteProvider(ark.id);
      expect(Prefs().defaultImageModel, isNull);
      expect(restarted.getSelectedProvider(), openAI);
    },
  );

  test(
    'ambiguous or missing default is never redirected to the active chat',
    () async {
      for (final accounts in [
        [openAI, ark, ark],
        [openAI],
      ]) {
        Prefs().saveAiProviders(accounts);
        Prefs().selectedAiService = openAI.id;
        await Prefs().saveDefaultImageModel((
          providerId: ark.id,
          model: 'manual',
        ));
        final container = ProviderContainer();
        addTearDown(container.dispose);
        expect(
          container.read(aiProvidersProvider.notifier).getDefaultImageModel(),
          isNull,
        );
      }
    },
  );

  test('one selected image request, exact destination, no hidden book fields or chat format', () async {
    for (final account in [openAI, ark]) {
      final target = CoverDestination(account);
      const selectedId = 'user-selected-model';
      final isArk = account == ark;
      expect(target.account, account);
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
        model: selectedId,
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
        'model': selectedId,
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
        job.generate(prompt: '再次生成', model: selectedId, active: () => true),
        _failure,
      );
      expect(requests, hasLength(1));
    }
  });

  test(
    'any model may be requested without guessing capabilities from its name',
    () {
      final custom = openAI.copyWith(
        id: 'custom',
        url: 'https://gateway.example.org/tenant/v1/images/generations',
        model: 'chat-model',
      );
      expect(CoverDestination(custom).endpoint.toString(), custom.url);
      final selected = CoverDestination(custom).recipient('text-only');
      expect(selected.model, 'text-only');
      expect(selected.currentApiKey, 'key-gpt');
      expect(custom.model, 'chat-model');
      final builtin = openAI.copyWith(
        id: 'deepseek',
        isBuiltin: true,
        url: 'https://api.deepseek.com/v1/chat/completions',
      );
      expect(CoverDestination(builtin).endpoint.path, '/v1/images/generations');
      expect(
        CoverDestination(custom.copyWith(url: zhipuPreset.url, title: '智谱'))
            .zhipu,
        isFalse,
      );
      for (final invalid in [
        custom.copyWith(url: 'http://insecure.invalid/v1'),
        custom.copyWith(url: 'https://example.org/v1?secret=value'),
        custom.copyWith(url: 'https://example.org/opaque'),
        custom.copyWith(protocol: AiProtocol.claude),
        custom.copyWith(enabled: false),
        custom.copyWith(apiKeys: []),
      ]) {
        expect(
          () => CoverDestination(invalid).recipient('any-model'),
          _failure,
        );
      }
    },
  );

  test('provider rejection keeps its code and message and does not re-send or echo secrets', () async {
    for (final status in [400, 200]) {
      final requests = <http.Request>[];
      final job = CoverGeneration(
        CoverDestination(openAI),
        transport: MockClient((request) async {
          requests.add(request);
          return http.Response.bytes(
            utf8.encode(
              jsonEncode({
                'error': {
                  'code': 'image_unsupported',
                  'message': '所选模型不支持生图 key-gpt private-prompt',
                },
              }),
            ),
            status,
          );
        }),
      );
      await expectLater(
        job.generate(
          prompt: 'private-prompt',
          model: 'only-text',
          active: () => true,
        ),
        throwsA(
          isA<CoverError>().having(
            (e) => e.message,
            'safe provider error',
            allOf(
              contains('image_unsupported'),
              contains('所选模型不支持生图'),
              isNot(contains('key-gpt')),
              isNot(contains('private-prompt')),
            ),
          ),
        ),
      );
      expect(jsonDecode(requests.single.body)['model'], 'only-text');
    }
  });

  test(
    'only an explicit Zhipu profile fetches its image with no key or redirect',
    () async {
      final p = zhipuPreset.copyWith(apiKeys: openAI.apiKeys);
      final destination = CoverDestination(p);
      final outbound = <http.Request>[];
      const link =
          'https://aigc-files.bigmodel.cn/artifact.jpg?signature=fixture';
      final request = CoverGeneration(
        destination,
        transport: MockClient((r) async {
          outbound.add(r);
          return r.method == 'POST'
              ? http.Response('{"data":[{"url":"$link"}]}', 200)
              : http.Response.bytes(coverPng(), 200);
        }),
      );
      final image = await request.generate(
        prompt: 'test',
        model: 'glm-image',
        active: () => true,
      );
      expect(image.png, isNotEmpty);
      expect(outbound.map((r) => r.method), ['POST', 'GET']);
      expect(
        outbound.first.url.toString(),
        'https://open.bigmodel.cn/api/paas/v4/images/generations',
      );
      expect(outbound.first.headers['authorization'], 'Bearer key-gpt');
      expect(jsonDecode(outbound.first.body), {
        'model': 'glm-image',
        'prompt': 'test',
        'size': '1024x1536',
      });
      expect(outbound.last.url.toString(), link);
      expect(outbound.last.headers.containsKey('authorization'), isFalse);
      expect(outbound.every((r) => !r.followRedirects), isTrue);
    },
  );

  test('Zhipu links fail closed on invalid host, credentials, scheme, port or cancellation', () async {
    final p = zhipuPreset.copyWith(apiKeys: openAI.apiKeys);
    final destination = CoverDestination(p);
    for (final link in [
      'https://unrelated.invalid/x',
      'https://foo.bigmodel.cn.example.org/x',
      'https://username@files.bigmodel.cn/x',
      'http://files.bigmodel.cn/x',
      'https://files.bigmodel.cn:8443/x',
      'https://files.bigmodel.cn/cancel',
    ]) {
      var calls = 0;
      var current = true;
      final request = CoverGeneration(
        destination,
        transport: MockClient((r) async {
          calls++;
          if (link.endsWith('/cancel')) current = false;
          return http.Response('{"data":[{"url":"$link"}]}', 200);
        }),
      );
      await expectLater(
        request.generate(
          prompt: 'test',
          model: 'glm-image',
          active: () => current,
        ),
        _failure,
      );
      expect(calls, 1);
    }
  });

  test('invalid authorization, cancellation and malformed or URL-only responses fail closed', () async {
    int calls = 0;
    Future<PreparedCover> run(
      http.Response response, {
      String key = 'mock-key',
      bool active = true,
    }) {
      final target = CoverDestination(
        openAI.copyWith(
          apiKeys: [AiApiKey(id: 'k', key: key)],
        ),
      );
      return CoverGeneration(
        target,
        transport: MockClient((r) async {
          calls++;
          return response;
        }),
      ).generate(prompt: 'draw', model: 'test-model', active: () => active);
    }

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
      final target = CoverDestination(openAI);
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
        job.generate(prompt: 'art', model: 'test-model', active: () => true),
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
