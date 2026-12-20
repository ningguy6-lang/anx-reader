import 'dart:io';

import 'package:anx_reader/service/vault/diagnostics.dart';
import 'package:anx_reader/service/vault/key.dart';
import 'package:anx_reader/service/vault/library.dart';
import 'package:anx_reader/service/vault/transport.dart';
import 'package:anx_reader/service/vault/vault.dart';
import 'package:anx_reader/utils/log/common.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'local_backup_test.dart' show library, addBook, pass;
import 'support/vault_tls.dart';

void main() {
  test('DAV accepts 200/204 writes, relative DAV hrefs, delayed listing and HTTPS GET redirect without credentials', () async {
    final root = await Directory.systemTemp.createTemp('dav-compat');
    addTearDown(() => root.delete(recursive: true));
    final log = <String>[];
    final sub = AnxLog.log.onRecord.listen((r) => log.add(r.message));
    addTearDown(sub.cancel);
    final (dav, trust) = await vaultTls(root);
    final cdn = await HttpServer.bindSecure(
      InternetAddress.loopbackIPv4,
      0,
      SecurityContext()
        ..useCertificateChain('${root.path}/cert.pem')
        ..usePrivateKey('${root.path}/key.pem'),
    );
    addTearDown(() => cdn.close(force: true));
    final files = <String, List<int>>{};
    final writes = <String>[];
    var first = true, redirects = 0;
    int putCode = 200;
    var scheme = 'https';
    cdn.listen((r) async {
      expect(r.headers.value('Authorization'), isNull);
      expect(r.method, 'GET');
      redirects++;
      r.response.add(files[r.uri.path]!);
      await r.response.close();
    });
    dav.listen((r) async {
      expect(r.headers.value('Authorization'), isNotNull);
      final bytes = await r.fold<List<int>>([], (a, b) => a..addAll(b));
      final p = r.uri.path;
      final res = r.response;
      if (!['GET', 'PROPFIND'].contains(r.method)) {
        writes.add('${r.method} $p');
      }
      switch (r.method) {
        case 'MKCOL':
          res.statusCode = p.endsWith(vaultRoot) ? 405 : 204;
        case 'PUT':
          res.statusCode = putCode;
          if (putCode == 200 || putCode == 204) files[p] = bytes;
        case 'GET':
          if (files.containsKey(p)) {
            res.statusCode = 302;
            res.headers.set(
              'location',
              '$scheme://127.0.0.1:${cdn.port}$p?signature=hidden',
            );
          } else {
            res.statusCode = 404;
          }
        case 'DELETE':
          expect(p, startsWith('/webdav/${vaultRoot}anx-probe-'));
          files.remove(p);
          res.statusCode = 204;
        case 'PROPFIND':
          res.statusCode = 207;
          final short = p.substring('/webdav'.length);
          res.write('<multistatus><response><href>$short</href></response>');
          if (!first) {
            for (final item in files.keys.where((s) => s.startsWith(p))) {
              res.write(
                '<response><href>${item.substring(7)}</href></response>',
              );
            }
          }
          res.write('</multistatus>');
          if (files.isNotEmpty) first = false;
      }
      await res.close();
    });
    final client = DavStore(
      'https://127.0.0.1:${dav.port}/webdav',
      'fixture',
      'only-in-test',
      context: trust,
    );
    addTearDown(client.close);
    expect(await client.probe(), false);
    expect(files, isEmpty);
    expect(redirects, 1);
    final name = 'branch-${token()}';
    expect(await client.put(name, [1, 2, 3]), true);
    expect((await client.get(name))!.bytes, [1, 2, 3]);
    expect(await client.branches(), [name]);
    scheme = 'http';
    await expectLater(client.get(name), throwsA(isA<VaultFailure>()));
    files.clear();
    scheme = 'https';
    putCode = 204;
    sqfliteFfiInit();
    final left = await library(root, 'left');
    final right = await library(root, 'right');
    await addBook(left, 'fixture');
    final key = PasswordCipher(pass), secondKey = PasswordCipher(pass);
    addTearDown(key.dispose);
    addTearDown(secondKey.dispose);
    final sender = Vault(client, Directory('${root.path}/sender'), key.call);
    final receiver = Vault(
      client,
      Directory('${root.path}/receiver'),
      secondKey.call,
    );
    final firstSync = await sender.run(
      snapshot: await captureLibrary(left.db, left.books),
    );
    expect(firstSync.conditional, false);
    expect(files.length, 2);
    expect(await client.branches(), hasLength(1));
    final secondSync = await receiver.run(
      snapshot: await captureLibrary(right.db, right.books),
    );
    expect(secondSync.digest, firstSync.digest);
    final row = (await right.db.query('tb_books')).single;
    expect(row['title'], 'fixture');
    final path = row['file_path'] as String;
    expect(await bookFile(right.books, path).exists(), false);
    await receiver.downloadBook(right.books, path);
    expect(await bookFile(right.books, path).readAsString(), 'fixture');
    expect(files.length, 2);
    // Reopen the journal with a new connection, as happens on each timer.
    // Publishing a metadata change to a known branch store only uploads
    // the new encrypted manifest. No test write or folder creation.
    writes.clear();
    final fresh = DavStore(
      'https://127.0.0.1:${dav.port}/webdav',
      'fixture',
      'only-in-test',
      context: trust,
    );
    addTearDown(fresh.close);
    await left.db.update('tb_books', {'title': 'fixture 2'});
    final next = await Vault(
      fresh,
      sender.dir,
      key.call,
    ).run(snapshot: await captureLibrary(left.db, left.books));
    expect(next.version, greaterThan(firstSync.version));
    expect(writes, [startsWith('PUT /webdav/${vaultRoot}branch-')]);
    expect(files, hasLength(3));
    putCode = 507;
    await expectLater(
      client.probe(),
      throwsA(
        isA<VaultFailure>().having(
          (e) => e.reason,
          'phase and code',
          contains('PUT 507'),
        ),
      ),
    );
    expect(
      log,
      containsAll([
        'Vault probePut 507',
        'Vault redirect 200',
        'Vault writeBranch 204',
      ]),
    );
    final allowed = SyncStage.values.map((stage) => stage.name);
    for (final line in log.where((l) => l.startsWith('Vault '))) {
      expect(line, matches(RegExp(r'^Vault [A-Za-z]+ [0-9]{1,3}$')));
      expect(allowed, contains(line.split(' ')[1]));
    }
  }, skip: Platform.environment['ANX_TEST_HTTPS'] != '1');
}
