import 'dart:convert';
import 'dart:io';

import 'package:anx_reader/service/vault/cloud_store.dart';
import 'package:anx_reader/service/vault/key.dart';
import 'package:anx_reader/service/vault/library.dart';
import 'package:anx_reader/service/vault/session.dart';
import 'package:anx_reader/service/vault/transport.dart';
import 'package:anx_reader/service/vault/vault.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'local_backup_test.dart' show addBook, library, pass;
import 'vault_session_test.dart' show TestStore;
import 'vault_test.dart' show Memory;

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  test('confirmed HTTP sync encrypts books, resumes and keeps import consent separate', () async {
    final tmp = await Directory.systemTemp.createTemp('vault-http-');
    addTearDown(() => tmp.delete(recursive: true));
    final local = await library(tmp, 'local');
    const title = 'Private book and title';
    await addBook(local, title);
    final remote = Memory();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final origin = 'http://127.0.0.1:${server.port}';
    final account = VaultAccount.webdav(address: '$origin/dav', user: 'reader');
    const password = 'app-password';
    var requests = 0;
    server.listen((request) async {
      requests++;
      final path = request.uri.path;
      expect(path, startsWith('/dav/$vaultRoot'));
      expect(
        request.headers.value('authorization'),
        'Basic ${base64Encode(utf8.encode('reader:$password'))}',
      );
      final name = path.substring('/dav/$vaultRoot'.length);
      final body = await request.fold<List<int>>(
        [],
        (b, chunk) => b..addAll(chunk),
      );
      final res = request.response;
      switch (request.method) {
        case 'PROPFIND':
          res.statusCode = 207;
          res.write('<multistatus>');
          for (final key in ['', ...remote.files.keys]) {
            res.write('<response><href>$path$key</href></response>');
          }
          res.write('</multistatus>');
        case 'GET':
          final blob = await remote.get(name);
          if (blob == null) {
            res.statusCode = 404;
          } else {
            res.headers.set('etag', blob.tag!);
            res.add(blob.bytes);
          }
        case 'PUT':
          final match = request.headers.value('if-match');
          res.statusCode = await remote.put(name, body, match: match)
              ? 201
              : 412;
        case 'DELETE':
          expect(name, startsWith('anx-probe-'));
          remote.files.remove(name);
          res.statusCode = 204;
        default:
          res.statusCode = 405;
      }
      await res.close();
    });

    final device = TestStore();
    VaultSession session() {
      final session = VaultSession(
        device,
        runner: (target, token, cipher, previous, existing) async {
          final store = openVaultStore(target, token);
          try {
            return await Vault(
              store,
              Directory('${tmp.path}/journal'),
              cipher.call,
            ).run(
              snapshot: await captureLibrary(local.db, local.books),
              requireExisting: existing,
            );
          } finally {
            store.close();
          }
        },
      );
      addTearDown(session.dispose);
      return session;
    }

    final first = session();
    await first.setRemember(true);
    Future<bool> connect([bool? choice]) => first.synchronize(
      endpoint: account,
      appToken: password,
      password: pass,
      confirmHttp: choice == null
          ? null
          : (host) async {
              expect(host, origin);
              expect(requests, 0);
              return choice;
            },
    );
    expect(await connect(), isFalse);
    expect(await connect(false), isFalse);
    expect(first.account, isNull);
    expect(requests, 0);
    expect(await connect(true), isTrue, reason: first.message);
    expect(remote.files, hasLength(2));
    for (final file in remote.files.values) {
      expect(latin1.decode(file.bytes), isNot(contains(title)));
    }
    expect(device.data, isNot(contains(password)));
    final before = requests;
    final resumed = session();
    expect(
      await resumed.synchronize(automatic: true),
      isTrue,
      reason: resumed.message,
    );
    expect(requests, greaterThan(before));
    expect(await resumed.synchronize(), isTrue, reason: resumed.message);
    final after = requests;
    expect(
      await resumed.synchronize(
        endpoint: VaultAccount.webdav(address: '$origin/other', user: 'reader'),
        appToken: password,
      ),
      isFalse,
    );
    expect(
      await resumed.synchronize(endpoint: account, appToken: 'new-token'),
      isFalse,
    );
    expect(await resumed.openOriginalSource(), isNull);
    expect(
      await resumed.openOriginalSource(confirmHttp: (_) async => false),
      isNull,
    );
    final source = (await resumed.openOriginalSource(
      confirmHttp: (_) async => true,
    ))!;
    addTearDown(source.close);
    expect(source.closed, isFalse);
    await resumed.lock();
    expect(source.closed, isTrue);
    expect(requests, after);

    final second = await library(tmp, 'second');
    final store = openVaultStore(account, password);
    addTearDown(store.close);
    final key = PasswordCipher(pass);
    addTearDown(key.dispose);
    final receiver = Vault(store, Directory('${tmp.path}/receiver'), key.call);
    await receiver.run(snapshot: await captureLibrary(second.db, second.books));
    final book = (await second.db.query('tb_books')).single;
    expect(book['title'], title);
    final path = book['file_path'] as String;
    await receiver.downloadBook(second.books, path);
    expect(await bookFile(second.books, path).readAsString(), title);
  });
}
