import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:anx_reader/dao/database.dart';
import 'package:anx_reader/service/vault/cloud_store.dart';
import 'package:anx_reader/service/vault/key.dart';
import 'package:anx_reader/service/vault/library.dart';
import 'package:anx_reader/service/vault/session.dart';
import 'package:anx_reader/service/vault/transport.dart';
import 'package:anx_reader/service/vault/vault.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/vault_tls.dart';
import 'vault_session_test.dart' show TestStore;
import 'vault_test.dart' show note, Memory;

const _sas = '?sv=2023-11-03&sr=c&sp=rwdl&sig=example%2B%2F%3D';
const _password = 'Test-vault-pass-42';
const _id = 'only-a-test-id', _secret = 'only-a-test-secret';
final _s3 = s3Credential(_id, _secret, 'synthetic-session');
final _failure = throwsA(isA<VaultFailure>());

VaultAccount _account(
  VaultBackend backend, {
  String endpoint = '',
  String prefix = '资料/Books',
  String bucket = 'sample-books',
  bool path = true,
}) => VaultAccount.cloud(
  backend: backend,
  bucket: bucket,
  region: 'us-west-004',
  endpoint: endpoint,
  prefix: prefix,
  pathStyle: path,
);

void main() {
  test('service presets route to a bucket, keep keys separate and scope local journals', () {
    final s3 = _account(VaultBackend.s3);
    expect(s3.address, 'https://sample-books.s3.us-west-004.amazonaws.com/');
    expect(
      _account(VaultBackend.s3, bucket: 'dotted.name').address,
      'https://s3.us-west-004.amazonaws.com/dotted.name',
    );
    expect(
      _account(VaultBackend.b2).address,
      'https://s3.us-west-004.backblazeb2.com/sample-books',
    );
    final r2 = _account(VaultBackend.r2, endpoint: '1' * 32);
    expect(
      r2.address,
      'https://${'1' * 32}.r2.cloudflarestorage.com/sample-books',
    );
    expect(r2.region, 'auto');
    final azure = _account(VaultBackend.azure, endpoint: 'account');
    expect(azure.address, 'https://account.blob.core.windows.net/sample-books');
    expect(
      _account(
        VaultBackend.compatible,
        endpoint: 'https://example.org:9000/',
        path: false,
      ).address,
      'https://sample-books.example.org:9000/',
    );
    expect(VaultAccount.restore(s3.toJson()), s3);
    expect(
      s3.journalKey,
      isNot(_account(VaultBackend.s3, prefix: 'other').journalKey),
    );
    expect(s3.journalKey, isNot(r2.journalKey));
    expect(s3.binding, isNot(azure.binding));
    for (final bad in [
      'http://example.org',
      'https://user:password@example.org',
      'https://example.org?key=123',
      'https://example.org/path',
      'https://example.org#x',
    ]) {
      expect(() => _account(VaultBackend.compatible, endpoint: bad), _failure);
    }
    for (final bad in ['../bad', '..', 'foo//bar', 'a?b', '%2F', 'a\\b']) {
      expect(() => _account(VaultBackend.s3, prefix: bad), _failure);
    }
    expect(() => _account(VaultBackend.r2, endpoint: 'a/b'), _failure);
    expect(() => _account(VaultBackend.s3, bucket: 'other/key'), _failure);
    expect(() => s3Credential('id\nbad', 'secret'), _failure);
    for (final bad in [
      'https://example.org/$_sas',
      '$_sas&comp=delete',
      '$_sas&sig=duplicate',
      '?sig=bad',
    ]) {
      expect(() => openVaultStore(azure, bad), _failure);
    }
  });

  test('switch is verified before replacing credentials. Restore, pause and address tamper', () async {
    final temp = await Directory.systemTemp.createTemp('vault-accounts-');
    addTearDown(() => temp.delete(recursive: true));
    final store = TestStore(), remote = Memory();
    final s3 = _account(VaultBackend.s3);
    final azure = _account(VaultBackend.azure, endpoint: 'account');
    var attempts = 0, fail = false;
    VaultSession make() {
      final session = VaultSession(
        store,
        runner: (account, credential, cipher, previous, existing) async {
          attempts++;
          if (account == azure) {
            expect(previous, isNull);
            expect(existing, isFalse);
            expect(credential, _sas);
          } else {
            expect(credential, _s3);
            expect(account, s3);
          }
          if (fail) throw StorageAuthorizationFailure('authorization failed');
          return Vault(
            remote,
            temp,
            cipher.call,
          ).run(upload: note('hello'), requireExisting: existing);
        },
      );
      addTearDown(session.dispose);
      return session;
    }

    final first = make();
    await first.setRemember(true);
    expect(
      await first.synchronize(endpoint: s3, appToken: _s3, password: _password),
      isTrue,
      reason: first.message,
    );
    final saved = store.data!;
    for (final value in [_id, _secret, _password, 'synthetic-session']) {
      expect(saved, isNot(contains(value)));
    }
    expect(
      await first.synchronize(endpoint: azure, password: _password),
      isFalse,
    );
    expect(attempts, 1);
    fail = true;
    expect(
      await first.synchronize(
        endpoint: azure,
        appToken: _sas,
        password: _password,
      ),
      isFalse,
    );
    expect(first.account, s3);
    expect(first.unlocked, isTrue);
    expect(
      await first.synchronize(endpoint: s3, appToken: _s3, password: _password),
      isFalse,
    );
    expect(first.unlocked, isTrue);
    expect(store.data, saved);
    fail = false;
    final restored = make();
    expect(
      await restored.synchronize(automatic: true),
      isTrue,
      reason: restored.message,
    );
    fail = true;
    await restored.synchronize(automatic: true);
    expect(restored.paused, isTrue);
    final count = attempts;
    await restored.synchronize(automatic: true);
    expect(attempts, count);
    store.data = jsonEncode(
      (jsonDecode(saved) as Map)..['prefix'] = 'different',
    );
    final tampered = make();
    await tampered.synchronize(automatic: true);
    expect(tampered.unlocked, isFalse);
    expect(attempts, count);
  });

  for (final azure in [false, true]) {
    final name = azure ? 'Azure Blob' : 'S3';
    test(
      '$name TLS, CAS, encrypted shelf, single-object book resume, pagination and fallback',
      () async {
        final temp = await Directory.systemTemp.createTemp('vault-object-');
        addTearDown(() => temp.delete(recursive: true));
        final (server, trusted) = await vaultTls(temp);
        final remote = _ObjectServer(azure);
        server.listen(remote.handle);
        final account = _account(
          azure ? VaultBackend.azure : VaultBackend.compatible,
          endpoint: 'https://127.0.0.1:${server.port}',
        );
        final credential = azure ? _sas : _s3;
        HttpStore connect([SecurityContext? ctx]) {
          final client = openVaultStore(account, credential, context: ctx);
          addTearDown(client.close);
          return client;
        }

        await expectLater(
          connect().probe(),
          throwsA(isA<HandshakeException>()),
        );
        final client = connect(trusted);
        final source = await File('${temp.path}/sample.pdf')
            .writeAsBytes(Uint8List(Vault.chunkSize * 2 + 113));
        final hash = await sha256.bind(source.openRead()).first;
        final pass = PasswordCipher(_password);
        addTearDown(pass.dispose);
        final sender = Vault(
          client,
          Directory('${temp.path}/sender'),
          pass.call,
        );
        final Library library = {
          'book/$hash': (
            value: <String, dynamic>{
              'title': 'SecretTitle',
              'author': 'author',
              'format': '.pdf',
              'size': await source.length(),
            },
            file: source,
          ),
        };
        final first = await sender.run(upload: library);
        expect(first.conditional, isTrue);
        expect(remote.booksWritten, 1);
        expect(remote.bookReads, [null]);
        expect(remote.files, hasLength(2));
        expect(
          remote.files.keys.every(
            (k) => k.startsWith('资料/Books/anx-vault-v1/'),
          ),
          isTrue,
        );
        for (final obj in remote.files.values) {
          expect(latin1.decode(obj.bytes), isNot(contains('SecretTitle')));
        }
        final stale = (await client.get('head'))!.tag;
        library.values.single.value['title'] = 'NewTitle';
        final second = await sender.run(upload: library);
        expect(second.version, first.version + 1);
        expect(await client.put('head', [0], match: stale), isFalse);
        expect(remote.booksWritten, 1);
        expect(remote.bookReads, [null]);
        sqfliteFfiInit();
        final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
        addTearDown(db.close);
        await db.execute(createBookSQL);
        await db.execute(createNoteSQL);
        await db.execute('ALTER TABLE tb_notes ADD COLUMN reader_note TEXT');
        await db.execute(createReadingTimeSQL);
        final books = await Directory('${temp.path}/books').create();
        final reader = PasswordCipher(_password);
        addTearDown(reader.dispose);
        final receiver = Vault(
          connect(trusted),
          Directory('${temp.path}/receiver'),
          reader.call,
        );
        final loaded = await receiver.run(
          snapshot: await captureLibrary(db, books),
        );
        expect(loaded.digest, second.digest);
        final row = (await db.query('tb_books')).single;
        expect(row['title'], 'NewTitle');
        final path = row['file_path'] as String;
        expect(await bookFile(books, path).exists(), isFalse);
        expect(remote.bookReads, [null]);
        remote.truncate = true;
        await expectLater(receiver.downloadBook(books, path), _failure);
        expect(await bookFile(books, path).exists(), isFalse);
        remote.truncate = false;
        await receiver.downloadBook(books, path);
        expect(remote.bookReads, [
          null,
          null,
          'bytes=${Vault.chunkSize + 60}-',
        ]);
        expect(await sha256.bind(bookFile(books, path).openRead()).first, hash);
        final bookKey = remote.files.keys.singleWhere(
          (k) => validId.hasMatch(k.split('/').last),
        );
        final book = remote.files[bookKey]!;
        final name = bookKey.split('/').last;
        final reset = await client.openBook(
          name,
          book.bytes.length,
          offset: 1,
          tag: '"changed"',
        );
        expect(reset.offset, 0);
        await reset.body.drain<void>();
        remote.invalidRange = true;
        await expectLater(
          client.openBook(name, book.bytes.length, offset: 1, tag: book.tag),
          throwsA(isA<InvalidBookRange>()),
        );
        remote.invalidRange = false;

        remote.rejectConditions = true;
        expect(await client.probe(), isFalse);
        await expectLater(client.put('head', [1]), _failure);
        remote.rejectConditions = false;
        remote.ignoreConditions = true;
        final old = await client.get('head');
        library.values.single.value['title'] = 'branch A';
        expect((await sender.run(upload: library)).conditional, isFalse);
        library.values.single.value['title'] = 'branch B';
        expect((await sender.run(upload: library)).conditional, isFalse);
        expect((await client.get('head'))!.tag, old!.tag);
        expect(await client.branches(), hasLength(2));
        expect(remote.continued, isTrue);
        await expectLater(client.put('head', [1]), _failure);
        remote.loop = true;
        await expectLater(client.branches(), _failure);
        remote.loop = false;
        remote.responseCode = 403;
        await expectLater(
          client.get('head'),
          throwsA(isA<StorageAuthorizationFailure>()),
        );
        remote.responseCode = 503;
        await expectLater(client.get('head'), throwsA(isA<VaultRetry>()));
        remote.responseCode = 302;
        final before = remote.requests;
        await expectLater(client.get('head'), _failure);
        expect(remote.requests, before + 1);
        expect(
          remote.deleted.every(
            (v) => v.contains('/probe-') && v.endsWith('/test'),
          ),
          isTrue,
        );
        expect(remote.deleted, isNotEmpty);
      },
      timeout: const Timeout(Duration(minutes: 2)),
      skip: Platform.environment['ANX_TEST_HTTPS'] != '1'
          ? 'Set ANX_TEST_HTTPS=1 for loopback TLS.'
          : false,
    );
  }
}

class _ObjectServer {
  _ObjectServer(this.azure);
  final bool azure;
  final files = <String, Blob>{};
  final bookReads = <String?>[], deleted = <String>[];
  int booksWritten = 0, requests = 0;
  bool ignoreConditions = false, truncate = false, invalidRange = false;
  bool rejectConditions = false;
  bool continued = false, loop = false;
  int? responseCode;

  Future<void> handle(HttpRequest req) async {
    final res = req.response;
    try {
      requests++;
      final bytes = await req
          .fold<BytesBuilder>(BytesBuilder(), (b, c) => b..add(c))
          .then((b) => b.takeBytes());
      final query = req.uri.queryParameters;
      final path = req.uri.pathSegments;
      expect(path.first, 'sample-books');
      final key = path.skip(1).join('/');
      final obj = files[key];
      final book = validId.hasMatch(path.last);
      final headers = req.headers;
      final match = headers.value('if-match');
      if (azure) {
        expect(query['sig'], 'example+/=');
        expect(headers.value('authorization'), isNull);
        expect(headers.value('x-ms-version'), '2023-11-03');
        if (req.method == 'PUT') {
          expect(headers.value('x-ms-blob-type'), 'BlockBlob');
        }
      } else {
        expect(query.containsKey('sig'), isFalse);
        _verifySignature(req, bytes);
      }
      if (responseCode != null) {
        res.statusCode = responseCode!;
        if (responseCode == 302) {
          res.headers.set('location', '/sample-books/redirect');
        }
        return;
      }
      if (key.isEmpty) {
        expect(req.method, 'GET');
        if (azure) {
          expect(query['restype'], 'container');
          expect(query['comp'], 'list');
        } else {
          expect(query['list-type'], '2');
        }
        final prefix = query['prefix']!;
        final names = files.keys
            .where((key) => key.startsWith(prefix))
            .toList();
        final marker = query[azure ? 'marker' : 'continuation-token'];
        const cursor = 'next+/=';
        if (marker != null) {
          continued = true;
          expect(marker, cursor);
        }
        final more = loop || (marker == null && names.length > 1);
        final page = marker == null ? names.take(1) : names.skip(1);
        res.headers.contentType = ContentType(
          'application',
          'xml',
          charset: 'utf-8',
        );
        if (azure) {
          res.write('<EnumerationResults><Blobs>');
          for (final n in page) {
            res.write('<Blob><Name>$n</Name></Blob>');
          }
          res.write(
            '</Blobs><NextMarker>${more ? cursor : ""}</NextMarker></EnumerationResults>',
          );
        } else {
          res.write(
            '<ListBucketResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/"><IsTruncated>$more</IsTruncated>',
          );
          for (final n in page) {
            res.write('<Contents><Key>$n</Key></Contents>');
          }
          if (more) {
            res.write('<NextContinuationToken>$cursor</NextContinuationToken>');
          }
          res.write('</ListBucketResult>');
        }
        return;
      }
      expect(key, startsWith('资料/Books/anx-vault-v1/'));
      switch (req.method) {
        case 'DELETE':
          deleted.add(key);
          files.remove(key);
          res.statusCode = azure ? 202 : 204;
        case 'PUT':
          if (rejectConditions && headers.value('if-none-match') != null) {
            res.statusCode = 501;
            return;
          }
          if (!ignoreConditions &&
              ((headers.value('if-none-match') == '*' && obj != null) ||
                  (match != null && match != obj?.tag))) {
            res.statusCode = 412;
            return;
          }
          if (book) booksWritten++;
          res.statusCode = azure ? 201 : 200;
          files[key] = (bytes: bytes, tag: '"${token()}"');
        case 'HEAD':
        case 'GET':
          if (obj == null) {
            res.statusCode = 404;
            return;
          }
          res.headers.set('ETag', obj.tag!);
          if (req.method == 'HEAD') return;
          var offset = 0;
          final range = headers.value('range');
          if (book) bookReads.add(range);
          if (range != null) {
            expect(headers.value('if-range'), isNull);
            expect(match, isNotNull);
            if (match != obj.tag) {
              res.statusCode = 412;
              return;
            }
            offset = int.parse(range.substring(6, range.length - 1));
            res.statusCode = 206;
            res.headers.set(
              'Content-Range',
              'bytes ${invalidRange ? 0 : offset}-${obj.bytes.length - 1}/${obj.bytes.length}',
            );
          }
          res.add(
            obj.bytes.sublist(
              offset,
              book && truncate ? Vault.chunkSize + 120 : null,
            ),
          );
        default:
          fail('unexpected method');
      }
    } finally {
      await res.close();
    }
  }

  // Independently reconstruct the signature from bytes and headers that
  // actually reached loopback, including the nonstandard port and cursor.
  void _verifySignature(HttpRequest req, Uint8List body) {
    final headers = req.headers;
    final auth = headers.value('authorization')!;
    final date = headers.value('x-amz-date')!;
    final day = date.substring(0, 8);
    final scope = '$day/us-west-004/s3/aws4_request';
    expect(auth, startsWith('AWS4-HMAC-SHA256 Credential=$_id/$scope, '));
    expect(headers.value('x-amz-security-token'), 'synthetic-session');
    final payload = headers.value('x-amz-content-sha256')!;
    if (payload != 'UNSIGNED-PAYLOAD') {
      expect(payload, sha256.convert(body).toString());
    } else {
      expect(req.method, 'PUT');
      expect(validId.hasMatch(req.uri.pathSegments.last), isTrue);
    }
    final signed = RegExp('SignedHeaders=([^,]+)').firstMatch(auth)!.group(1)!;
    final keys = signed.split(';');
    for (final h in [
      'host',
      'x-amz-security-token',
      'if-match',
      'range',
      'if-none-match',
    ]) {
      if (headers.value(h) != null) expect(keys, contains(h));
    }
    final lines = keys.map((name) => '$name:${headers.value(name)}\n').join();
    final q = req.uri.query.isEmpty
        ? ''
        : (req.uri.query.split('&')..sort()).join('&');
    final canonical = [
      req.method,
      req.uri.path,
      q,
      lines,
      signed,
      payload,
    ].join('\n');
    final toSign = [
      'AWS4-HMAC-SHA256',
      date,
      scope,
      sha256.convert(utf8.encode(canonical)),
    ].join('\n');
    List<int> key = utf8.encode('AWS4$_secret');
    for (final step in scope.split('/')) {
      key = Hmac(sha256, key).convert(utf8.encode(step)).bytes;
    }
    expect(
      auth,
      endsWith('Signature=${Hmac(sha256, key).convert(utf8.encode(toSign))}'),
    );
  }
}
