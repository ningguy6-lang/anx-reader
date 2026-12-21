import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:anx_reader/service/sync/webdav_connection.dart';
import 'package:anx_reader/service/vault/transport.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/vault_tls.dart';

class _ControlledDownload implements HttpClientAdapter {
  final source = StreamController<Uint8List>();

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async => ResponseBody(source.stream, 200);

  @override
  void close({bool force = false}) {
    source.close();
  }
}

void main() {
  test(
    'a slow decoder pauses the HTTP source and cancellation releases it',
    () async {
      final dav = WebDavConnection(
        Uri.parse('https://unused.invalid/dav/'),
        'test',
        'only',
      );
      addTearDown(dav.close);
      final adapter = _ControlledDownload();
      dav.client.c.httpClientAdapter = adapter;
      final response = await dav.request('GET', 'book', onResponse: (_, _) {});
      final reader = response.body.listen((_) {});
      addTearDown(reader.cancel);
      reader.pause();
      await Future<void>.delayed(Duration.zero);
      expect(adapter.source.isPaused, isTrue);
      reader.resume();
      await Future<void>.delayed(Duration.zero);
      expect(adapter.source.isPaused, isFalse);
      await reader.cancel();
      expect(adapter.source.hasListener, isFalse);
    },
  );

  test(
    'Nutstore normalizes its mount and preserves schemes and subfolders',
    () {
      for (final path in ['', '/', '/dav', '/dav/', '//dav//']) {
        expect(
          normalizeDavAddress(' https://dav.jianguoyun.com$path '),
          nutstoreRoot,
        );
        expect(
          normalizeDavAddress(' http://dav.jianguoyun.com$path '),
          'http://dav.jianguoyun.com/dav/',
        );
      }
      expect(
        normalizeDavAddress('${nutstoreRoot}folder/books'),
        '${nutstoreRoot}folder/books',
      );
      expect(
        normalizeDavAddress('https://other.invalid/dav'),
        'https://other.invalid/dav',
      );
      expect(
        normalizeDavAddress('https://dav.jianguoyun.com.other.invalid/'),
        'https://dav.jianguoyun.com.other.invalid/',
      );
      expect(
        () => DavStore('https://dav.jianguoyun.com/wrong/', 'user', 'x'),
        throwsA(
          isA<VaultFailure>().having(
            (e) => e.reason,
            'address',
            contains(nutstoreRoot),
          ),
        ),
      );
    },
  );

  group('HTTPS WebDAV collection handling', () {
    const root = '/dav/$vaultRoot';
    const probe = '${root}anx-probe-';
    final calls = <String>[];
    final files = <String, List<int>>{};
    late DavStore client;
    bool exists = false, isFile = false, race = false, requireBare = false;
    int? createError, listingError, putError;
    var rejectConditional = false;
    setUp(() async {
      calls.clear();
      files.clear();
      exists = isFile = race = requireBare = rejectConditional = false;
      createError = listingError = putError = null;
      final dir = await Directory.systemTemp.createTemp('anx-dav-path-');
      addTearDown(() => dir.delete(recursive: true));
      final (http, trust) = await vaultTls(dir);
      client = DavStore(
        'https://127.0.0.1:${http.port}/dav/',
        'test',
        'fake',
        context: trust,
      );
      addTearDown(client.close);
      http.listen((r) async {
        final p = r.uri.path;
        final res = r.response;
        final body = await r.fold<List<int>>([], (a, b) => a..addAll(b));
        calls.add('${r.method} $p');
        expect(r.headers.value('authorization'), isNotNull);
        switch (r.method) {
          case 'MKCOL':
            expect(body, isEmpty);
            expect(p, anyOf(root, root.substring(0, root.length - 1)));
            if (race) {
              exists = true;
              res.statusCode = 400;
            } else if (createError != null) {
              res.statusCode = createError!;
            } else if (requireBare && p.endsWith('/')) {
              res.statusCode = 400;
            } else {
              exists = true;
              res.statusCode = 201;
            }
          case 'PROPFIND':
            expect(p, root);
            if (listingError != null || !exists) {
              res.statusCode = listingError ?? 404;
              break;
            }
            res.statusCode = 207;
            res.write(
              '<D:multistatus xmlns:D="DAV:"><D:response>'
              '<D:href>$root</D:href><D:propstat><D:prop><D:resourcetype>'
              '${isFile ? "" : "<D:collection/>"}'
              '</D:resourcetype></D:prop><D:status>HTTP/1.1 200 OK</D:status>'
              '</D:propstat></D:response>',
            );
            if (r.headers.value('depth') == '1') {
              for (final file in files.keys) {
                res.write('<D:response><D:href>$file</D:href></D:response>');
              }
            }
            res.write('</D:multistatus>');
          case 'PUT':
            expect(exists, true);
            expect(p, startsWith(probe));
            expect(body, hasLength(32));
            if (putError != null) {
              res.statusCode = putError!;
            } else if (rejectConditional &&
                r.headers.value('if-none-match') != null) {
              res.statusCode = 400;
            } else {
              files[p] = body;
              res.statusCode = 201;
            }
          case 'GET':
            expect(p, startsWith(probe));
            if (files.containsKey(p)) {
              res.add(files[p]!);
            } else {
              res.statusCode = 404;
            }
          case 'DELETE':
            expect(p, startsWith(probe));
            expect(files.remove(p), isNotNull);
            res.statusCode = 204;
          default:
            fail(r.method);
        }
        await res.close();
      });
    });

    test('existing vault never creates a test folder and leaves other objects intact', () async {
      exists = true;
      createError = 400;
      rejectConditional = true;
      files['${root}head'] = [1, 2, 3];
      expect(await client.probe(), false);
      expect(calls.where((s) => s.startsWith('MKCOL')), isEmpty);
      expect(files, {
        '${root}head': [1, 2, 3],
      });
      expect(calls.where((s) => s.startsWith('DELETE ')), hasLength(1));
    });
    test(
      '400 on trailing slash retries only the same fixed directory',
      () async {
        requireBare = true;
        expect(await client.probe(), false);
        expect(calls.where((s) => s.startsWith('MKCOL')), [
          'MKCOL $root',
          'MKCOL ${root.substring(0, root.length - 1)}',
        ]);
        expect(files, isEmpty);
      },
    );
    test('a concurrent MKCOL 400 is accepted only after listing confirms the directory', () async {
      race = true;
      expect(await client.probe(), false);
      expect(calls.where((s) => s.startsWith('MKCOL')), ['MKCOL $root']);
      expect(calls.where((s) => s.startsWith('PROPFIND')), hasLength(3));
    });
    test(
      'persistent 400 never writes an object or deletes a directory',
      () async {
        createError = 400;
        await expectLater(
          client.probe(),
          throwsA(
            isA<VaultFailure>().having(
              (e) => e.reason,
              'step and code',
              contains('MKCOL 400'),
            ),
          ),
        );
        expect(
          calls.every(
            (s) => s.startsWith('MKCOL ') || s.startsWith('PROPFIND '),
          ),
          true,
        );
      },
    );
    test('a file with the same name is never reused as a folder', () async {
      exists = isFile = true;
      await expectLater(client.probe(), throwsA(isA<VaultFailure>()));
      expect(calls, ['PROPFIND $root']);
    });
    test('login and rate limits abort without MKCOL or retry', () async {
      listingError = 401;
      await expectLater(
        client.probe(),
        throwsA(isA<DavAuthorizationFailure>()),
      );
      listingError = 429;
      await expectLater(client.probe(), throwsA(isA<VaultRetry>()));
      expect(calls, ['PROPFIND $root', 'PROPFIND $root']);
    });
    test('failed conditional creation does not delete or overwrite an existing object', () async {
      exists = true;
      putError = 412;
      await expectLater(client.probe(), throwsA(isA<VaultFailure>()));
      expect(calls.where((s) => s.startsWith('PUT ')), hasLength(1));
      expect(calls.where((s) => s.startsWith('DELETE ')), isEmpty);
    });
  }, skip: Platform.environment['ANX_TEST_HTTPS'] != '1');
}
