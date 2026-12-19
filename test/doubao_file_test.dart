import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:anx_reader/service/voice/config.dart';
import 'package:anx_reader/service/voice/doubao_file.dart';
import 'package:anx_reader/service/voice/speech.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const _link = 'https://media.example.org/track.MP3?sig=ab%2Bcd%2f&b=x+y';
const _ok = '20000000';
http.Response _reply(String code, [String body = '{}', int status = 200]) =>
    http.Response.bytes(
      utf8.encode(body),
      status,
      headers: {'X-Api-Status-Code': code, 'X-Api-Message': 'private-echo'},
    );
final _error = throwsA(isA<SpeechError>());

class _ProxyClient extends Fake implements HttpClient {
  bool strict = false;
  @override
  set badCertificateCallback(
    bool Function(X509Certificate, String, int)? callback,
  ) {
    strict = callback == null;
  }

  @override
  set connectionTimeout(Duration? duration) {}
  @override
  void close({bool force = false}) {}
}

void main() {
  test(
    'file speech uses strict certificate checks independent of proxy settings',
    () {
      final client = _ProxyClient();
      HttpOverrides.runZoned(() {
        final job = DoubaoFileSpeech('fixture-key');
        expect(client.strict, isTrue);
        job.close();
      }, createHttpClient: (_) => client);
    },
  );

  testWidgets(
    'AUC submits the exact signed link once, polls with a stable fresh ID under backoff',
    (tester) async {
      final requests = <http.Request>[];
      final statuses = <FileSpeechStatus>[];
      final responses = [
        _reply(_ok),
        _reply('20000002'),
        _reply('20000001'),
        _reply(_ok, '{"result":{"text":"识别成功。"}}'),
      ];
      final job = DoubaoFileSpeech(
        'unit-key',
        client: MockClient((r) async {
          requests.add(r);
          return responses.removeAt(0);
        }),
        onStatus: statuses.add,
      );
      final result = job.recognizeLink(' $_link ');
      await tester.pump();
      expect(requests, hasLength(2));
      await tester.pump(const Duration(seconds: 1));
      expect(requests, hasLength(2));
      await tester.pump(const Duration(seconds: 1));
      expect(requests, hasLength(3));
      await tester.pump(const Duration(seconds: 4));
      expect(await result, '识别成功。');
      expect(statuses, [
        FileSpeechStatus.submitting,
        FileSpeechStatus.queued,
        FileSpeechStatus.processing,
      ]);
      expect(
        job.taskId,
        matches(
          r'^[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$',
        ),
      );
      expect(requests, hasLength(4));
      for (final r in requests) {
        final submit = r == requests.first;
        expect(
          r.url.toString(),
          'https://openspeech.bytedance.com/api/v3/auc/bigmodel/${submit ? 'submit' : 'query'}',
        );
        expect(r.method, 'POST');
        expect(r.followRedirects, isFalse);
        expect(r.headers['content-type'], 'application/json');
        expect(r.headers['x-api-key'], 'unit-key');
        expect(r.headers['x-api-resource-id'], 'volc.seedasr.auc');
        expect(r.headers['x-api-request-id'], job.taskId);
        expect(r.headers['x-api-sequence'], submit ? '-1' : isNull);
        final payload = jsonDecode(utf8.decode(r.bodyBytes));
        if (!submit) {
          expect(payload, isEmpty);
          continue;
        }
        expect(payload['user'], {'uid': '豆包语音'});
        expect(payload['audio'], {
          'url': _link,
          'format': 'mp3',
          'codec': 'raw',
        });
        expect(payload['request']['model_name'], 'bigmodel');
        expect(payload['request']['enable_itn'], true);
        expect(payload['request']['enable_punc'], false);
        expect(payload['request']['show_utterances'], false);
      }
      await expectLater(job.recognizeLink(_link), _error);
      expect(requests, hasLength(4));
    },
  );

  test(
    'stopping at query limit retains ID, resuming never submits again',
    () async {
      final calls = <http.Request>[];
      final job = DoubaoFileSpeech(
        'key',
        maxQueries: 1,
        client: MockClient((r) async {
          calls.add(r);
          return _reply(calls.length == 1 ? _ok : '20000001');
        }),
      );
      await expectLater(job.recognizeLink(_link), _error);
      final resume = DoubaoFileSpeech(
        'key',
        client: MockClient((r) async {
          calls.add(r);
          return _reply(
            _ok,
            '{"result":{"utterances":[{"text":"甲"},{"text":"乙"}]}}',
          );
        }),
      );
      expect(await resume.query(job.taskId!), '甲\n乙');
      expect(calls.map((r) => r.url.pathSegments.last), [
        'submit',
        'query',
        'query',
      ]);
      expect(calls.last.headers['X-Api-Request-Id'], job.taskId);
      expect(calls.last.body, '{}');
    },
  );

  testWidgets(
    'cancel during submission or query backoff never advances a late task',
    (tester) async {
      for (final duringSubmit in [true, false]) {
        final pending = Completer<http.Response>();
        int calls = 0;
        final job = DoubaoFileSpeech(
          'key',
          client: MockClient((r) async {
            calls++;
            if (duringSubmit) return pending.future;
            return _reply(calls == 1 ? _ok : '20000002');
          }),
        );
        final failure = expectLater(job.recognizeLink(_link), _error);
        await tester.pump();
        job.close();
        pending.complete(_reply(_ok));
        await tester.pump(const Duration(minutes: 2));
        await failure;
        expect(calls, duringSubmit ? 1 : 2);
      }
    },
  );

  test('bad input or invalid credentials do not call the provider', () async {
    var calls = 0;
    DoubaoFileSpeech service([String key = 'key']) => DoubaoFileSpeech(
      key,
      client: MockClient((r) async {
        calls++;
        return _reply('45000001');
      }),
    );
    for (final link in [
      '',
      'file:///a.wav',
      'https://user:pass@example.org/a',
      'http://localhost:8000/a',
      'http://[::1]/a',
      'https://a.test/f\nx',
    ]) {
      await expectLater(service().recognizeLink(link), _error);
    }
    await expectLater(service('key\ninjected').recognizeLink(_link), _error);
    await expectLater(service().query('a\r\nb'), _error);
    expect(calls, 0);
  });

  test('auth, redirect, provider and malformed failures never re-submit or expose responses', () async {
    for (final response in [
      _reply(_ok, 'private-echo', 403),
      _reply(_ok, 'private-echo', 307),
      _reply('45000006'),
      _reply('20000003'),
      _reply(_ok, '{"result":{"text":""}}'),
      _reply(_ok, 'invalid private-echo'),
      http.Response('{"result":{"text":"private-echo"}}', 200),
    ]) {
      int calls = 0;
      final job = DoubaoFileSpeech(
        'key',
        client: MockClient((r) async {
          calls++;
          return response;
        }),
      );
      await expectLater(
        job.query('task-01'),
        throwsA(
          isA<SpeechError>().having(
            (e) => e.message,
            'message',
            isNot(contains('private-echo')),
          ),
        ),
      );
      expect(calls, 1);
    }
  });

  testWidgets(
    'busy queries retry three times without sending another recording',
    (tester) async {
      final requests = <http.Request>[];
      final engine = DoubaoRecordedSpeech(
        'mock',
        client: MockClient((request) async {
          requests.add(request);
          return _reply(requests.length == 1 ? _ok : '55000031');
        }),
      )..add(Uint8List.fromList([1, 2]));
      addTearDown(engine.close);
      final failure = expectLater(engine.finish(), _error);
      await tester.pump();
      expect(requests, hasLength(1));
      await tester.pump(const Duration(milliseconds: 150));
      for (var i = 0; i < 3; i++) {
        expect(requests, hasLength(2 + i));
        await tester.pump(const Duration(milliseconds: 400));
      }
      await failure;
      await tester.pump(const Duration(minutes: 1));
      expect(requests, hasLength(5));
      expect(requests.first.url.pathSegments.last, 'submit');
      for (final request in requests.skip(1)) {
        expect(request.url.pathSegments.last, 'query');
        expect(request.headers['X-Api-Request-Id'], engine.taskId);
        expect(request.body, '{}');
      }
    },
  );

  test(
    'a rejected or interrupted submission never falls back to flash or a URL',
    () async {
      final ids = <String>{};
      for (final code in ['45000006', '45000010', '55000031', 'offline']) {
        final requests = <http.Request>[];
        final engine = DoubaoRecordedSpeech(
          'mock',
          client: MockClient((request) async {
            requests.add(request);
            if (code == 'offline') throw const SocketException('private-echo');
            return _reply(code, 'private-echo');
          }),
        )..add(Uint8List.fromList([1, 2]));
        addTearDown(engine.close);
        await expectLater(
          engine.finish(),
          throwsA(
            isA<SpeechError>().having(
              (error) => error.message,
              'safe error',
              code == '45000006'
                  ? contains('直传')
                  : isNot(contains('private-echo')),
            ),
          ),
        );
        expect(requests.single.url.pathSegments.last, 'submit');
        expect(
          requests.single.headers['X-Api-Resource-Id'],
          'volc.seedasr.auc',
        );
        final id = requests.single.headers['X-Api-Request-Id']!;
        expect(ids.add(id), isTrue);
        if (code == 'offline') expect(engine.taskId, id);
        if (code.startsWith('45')) expect(engine.taskId, isNull);
      }
    },
  );

  testWidgets(
    'silent recording stays local and cancellation stops the delayed query',
    (tester) async {
      for (final silent in [true, false]) {
        int calls = 0;
        final engine = DoubaoRecordedSpeech(
          'mock',
          client: MockClient((request) async {
            calls++;
            return _reply(_ok);
          }),
        )..add(Uint8List.fromList([0, silent ? 0 : 1]));
        final failure = expectLater(engine.finish(), _error);
        await tester.pump();
        engine.close();
        await tester.pump(const Duration(minutes: 1));
        await failure;
        expect(calls, silent ? 0 : 1);
      }
    },
  );

  for (final mode in DoubaoFileMode.values) {
    test(
      '${mode.name} streams Base64 without a local filename or staging service',
      () async {
        final flash = mode == DoubaoFileMode.flash;
        final dir = await Directory.systemTemp.createTemp('anx-voice-');
        addTearDown(() => dir.delete(recursive: true));
        final source = Uint8List.fromList(
          List.generate(150001, (i) => i % 251),
        );
        final file = await File('${dir.path}/private-recording.WAV')
            .writeAsBytes(source);
        final chunks = <List<int>>[];
        late http.BaseRequest request;
        final queries = <http.BaseRequest>[];
        final queryBodies = <String>[];
        int calls = 0;
        final job = DoubaoFileSpeech(
          'unit-key',
          mode: mode,
          client: MockClient.streaming((r, body) async {
            calls++;
            if (calls == 1) {
              request = r;
              await body.forEach(chunks.add);
            } else {
              queries.add(r);
              queryBodies.add(await body.bytesToString());
            }
            return http.StreamedResponse(
              Stream.value(
                utf8.encode(
                  !flash && calls == 1 ? '{}' : '{"result":{"text":"直传成功"}}',
                ),
              ),
              200,
              headers: {
                'x-api-status-code': _ok,
                'X-Tt-Logid': 'ignored invalid value',
              },
            );
          }),
        );
        expect(await job.recognizeFile(file), '直传成功');
        expect(calls, flash ? 1 : 2);
        if (flash) {
          expect(job.taskId, isNull);
        } else {
          expect(job.taskId, request.headers['X-Api-Request-Id']);
          expect(queries.single.url.pathSegments.last, 'query');
          expect(queries.single.headers['X-Api-Request-Id'], job.taskId);
          expect(queries.single.headers['X-Tt-Logid'], isNull);
          expect(queryBodies.single, '{}');
        }
        expect(
          request.url.toString(),
          'https://openspeech.bytedance.com/api/v3/auc/bigmodel/${flash ? 'recognize/flash' : 'submit'}',
        );
        expect(
          request.headers['X-Api-Resource-Id'],
          flash ? 'volc.bigasr.auc_turbo' : 'volc.seedasr.auc',
        );
        expect(request.headers['X-Api-Key'], 'unit-key');
        expect(request.headers['X-Api-Sequence'], '-1');
        expect(request.followRedirects, isFalse);
        expect(chunks.length, greaterThan(3));
        final bytes = chunks.expand((part) => part).toList();
        expect(bytes.length, request.contentLength);
        final json = utf8.decode(bytes);
        expect(json, isNot(contains('private-recording')));
        final body = jsonDecode(json);
        expect(body['audio'], {
          'data': base64Encode(source),
          if (!flash) 'format': 'wav',
        });
        expect(body['request']['model_name'], 'bigmodel');
      },
    );
  }

  test('direct audio rejects oversized, empty and unsupported input before network', () async {
    final dir = await Directory.systemTemp.createTemp('anx-voice-');
    addTearDown(() => dir.delete(recursive: true));
    final empty = await File('${dir.path}/empty.ogg').create();
    final text = await File('${dir.path}/misc.txt').writeAsString('data');
    final large = File('${dir.path}/large.mp3');
    final handle = await large.open(mode: FileMode.write);
    await handle.truncate(DoubaoFileSpeech.maxFileBytes + 1);
    await handle.close();
    int calls = 0;
    for (final file in [empty, text, large]) {
      final job = DoubaoFileSpeech(
        'key',
        client: MockClient((_) async {
          calls++;
          return _reply('45000001');
        }),
      );
      await expectLater(job.recognizeFile(file), _error);
    }
    expect(calls, 0);
  });
}
