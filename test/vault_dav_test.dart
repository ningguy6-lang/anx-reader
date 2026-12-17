import 'dart:io';
import 'dart:convert';
import 'dart:typed_data';

import 'package:anx_reader/dao/database.dart';
import 'package:anx_reader/service/vault/vault.dart';
import 'package:anx_reader/service/vault/key.dart';
import 'package:anx_reader/service/vault/library.dart';
import 'package:crypto/crypto.dart';
import 'package:image/image.dart' as image;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:anx_reader/service/vault/transport.dart';

// Optional live HTTP test, bound only to loopback. No static private keys.
void main() {
  test(
    'HTTPS WebDAV probes TLS, conditions, single-file streaming and restart/Range',
    () async {
      final temp = await Directory.systemTemp.createTemp('anx-https-');
      addTearDown(() => temp.delete(recursive: true));
      final cert = '${temp.path}/cert.pem', key = '${temp.path}/key.pem';
      Future<void> openssl(List<String> args) async {
        final proc = await Process.run(
          'openssl',
          args,
          workingDirectory: temp.path,
        );
        expect(proc.exitCode, 0, reason: proc.stderr.toString());
      }

      await openssl([
        'req',
        '-x509',
        '-newkey',
        'rsa:2048',
        '-nodes',
        '-days',
        '1',
        '-subj',
        '/CN=Anx test root',
        '-addext',
        'basicConstraints=critical,CA:TRUE',
        '-addext',
        'keyUsage=critical,keyCertSign,cRLSign',
        '-keyout',
        'ca.key',
        '-out',
        'ca.pem',
      ]);
      await openssl([
        'req',
        '-new',
        '-newkey',
        'rsa:2048',
        '-nodes',
        '-subj',
        '/CN=localhost',
        '-keyout',
        key,
        '-out',
        'server.csr',
      ]);
      await File('${temp.path}/ext').writeAsString(
        'basicConstraints=CA:FALSE\nsubjectAltName=IP:127.0.0.1,DNS:localhost\nextendedKeyUsage=serverAuth\nkeyUsage=digitalSignature,keyEncipherment\n',
      );
      await openssl([
        'x509',
        '-req',
        '-days',
        '1',
        '-in',
        'server.csr',
        '-CA',
        'ca.pem',
        '-CAkey',
        'ca.key',
        '-CAcreateserial',
        '-extfile',
        'ext',
        '-out',
        cert,
      ]);
      final ctx = SecurityContext()
        ..useCertificateChain(cert)
        ..usePrivateKey(key);
      final server = await HttpServer.bindSecure(
        InternetAddress.loopbackIPv4,
        0,
        ctx,
      );
      addTearDown(() => server.close(force: true));
      final files = <String, Blob>{};
      bool ignored = false;
      final reads = <String?>[], writes = <String>[];
      final cover = image.encodePng(image.Image(width: 12, height: 18));
      String? coverObject;
      int coverGets = 0;
      bool truncate = false, rejectRange = false, badRange = false;
      server.listen((r) async {
        final path = r.uri.path;
        final response = r.response;
        if (validId.hasMatch(path.split('/').last)) {
          final object = File('${temp.path}/${path.split('/').last}');
          if (r.method == 'PUT') {
            expect(r.headers.value('if-none-match'), '*');
            if (r.contentLength == cover.length + 60) {
              expect(coverObject, isNull);
              coverObject = path;
            } else {
              expect(r.contentLength, greaterThan(32 * Vault.chunkSize));
              writes.add(path);
            }
            await r.cast<List<int>>().pipe(object.openWrite());
            expect(await object.length(), r.contentLength);
            response.statusCode = 201;
          } else {
            expect(r.method, 'GET');
            expect(r.headers.value('accept-encoding'), 'identity');
            if (path == coverObject) {
              coverGets++;
              response.contentLength = await object.length();
              await response.addStream(object.openRead());
              await response.close();
              return;
            }
            expect(path, writes.single);
            final range = r.headers.value('range');
            reads.add(range);
            const tag = '"original"';
            final length = await object.length();
            response.headers.set('ETag', tag);
            int start = 0;
            if (range != null) {
              expect(r.headers.value('if-range'), tag);
              start = int.parse(range.substring(6, range.length - 1));
              if (rejectRange) {
                response.statusCode = 416;
                await response.close();
                return;
              }
              response.statusCode = 206;
              response.headers.set(
                'Content-Range',
                'bytes ${badRange ? 0 : start}-${length - 1}/$length',
              );
              if (badRange) {
                await response.close();
                return;
              }
            }
            if (truncate) {
              // Valid HTTP response ending in the middle of an AEAD frame.
              await response.addStream(
                object.openRead(start, Vault.chunkSize + 800),
              );
            } else {
              response.contentLength = length - start;
              await response.addStream(object.openRead(start));
            }
          }
          await response.close();
          return;
        }
        final body = await r.fold<List<int>>([], (a, b) => a..addAll(b));
        final old = files[path];
        switch (r.method) {
          case 'MKCOL':
            response.statusCode = 201;
            break;
          case 'PROPFIND':
            response.statusCode = 207;
            response.write(
              '<d:multistatus xmlns:d="DAV:">${files.keys.where((p) => p.startsWith(path)).map((p) => "<d:response><d:href>$p</d:href></d:response>").join()}</d:multistatus>',
            );
            break;
          case 'GET':
            if (old == null) {
              response.statusCode = 404;
            } else {
              response.headers.set('etag', old.tag!);
              response.add(old.bytes);
            }
            break;
          case 'DELETE':
            expect(path, startsWith('/dav/anx-probe-'));
            files.remove(path);
            response.statusCode = 204;
            break;
          case 'PUT':
            final match = r.headers.value('if-match');
            final none = r.headers.value('if-none-match');
            if (!ignored &&
                ((none == '*' && old != null) ||
                    (match != null && match != old?.tag))) {
              response.statusCode = 412;
            } else {
              response.statusCode = old == null ? 201 : 204;
              files[path] = (bytes: body, tag: '"${token()}"');
            }
            break;
          default:
            response.statusCode = 405;
        }
        await response.close();
      });
      final url = 'https://127.0.0.1:${server.port}/dav/';
      final untrusted = DavStore(url, 'test', 'local');
      addTearDown(untrusted.close);
      await expectLater(untrusted.probe(), throwsA(isA<HandshakeException>()));
      final dav = DavStore(
        url,
        'test',
        'local',
        context: SecurityContext()
          ..setTrustedCertificates('${temp.path}/ca.pem'),
      );
      addTearDown(dav.close);
      expect(await dav.probe(), true);
      expect(files, isEmpty);
      expect(await dav.put('head', utf8.encode('a')), true);
      final old = (await dav.get('head'))!;
      expect(await dav.put('head', [1], match: old.tag), true);
      expect(await dav.put('head', [2], match: old.tag), false);
      ignored = true;
      expect(await dav.probe(), false);
      expect(files.keys, ['/dav/anx-vault-v1/head']);
      files.clear();
      ignored = false;
      sqfliteFfiInit();
      final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
      addTearDown(db.close);
      await db.execute(createBookSQL);
      await db.execute(createNoteSQL);
      await db.execute('ALTER TABLE tb_notes ADD COLUMN reader_note TEXT');
      await db.execute(createReadingTimeSQL);
      final books = await Directory('${temp.path}/books').create();
      final source = File('${temp.path}/big.pdf');
      final size = int.parse(Platform.environment['ANX_TEST_BOOK_MIB'] ?? '34');
      final file = await source.open(mode: FileMode.write);
      final data = Uint8List(Vault.chunkSize);
      for (var i = 0; i < size; i++) {
        data[0] = i % 256;
        await file.writeFrom(data);
      }
      await file.writeFrom([1, 2, 3]);
      await file.close();
      final hash = await sha256.bind(source.openRead()).first;
      const pass = 'ReaderTest-example-123';
      final cipher = PasswordCipher(pass);
      addTearDown(cipher.dispose);
      final sender = Vault(dav, Directory('${temp.path}/a'), cipher.call);
      final art = await File('${temp.path}/source.png').writeAsBytes(cover);
      final initial = await sender.run(
        upload: {
          'book/$hash': (
            value: <String, dynamic>{
              'title': 'Big',
              'author': 'Test',
              'format': '.pdf',
              'size': await source.length(),
            },
            file: source,
          ),
          'cover/$hash': (
            value: <String, dynamic>{
              'sha256': sha256.convert(cover).toString(),
              'format': '.png',
              'size': cover.length,
            },
            file: art,
          ),
        },
      );
      expect(writes, hasLength(1));
      expect(reads, [null]);
      expect(coverGets, 1);
      final other = PasswordCipher(pass);
      addTearDown(other.dispose);
      final dir = Directory('${temp.path}/b');
      final receiver = Vault(dav, dir, other.call);
      final shelf = await receiver.run(
        snapshot: await captureLibrary(db, books),
      );
      expect(shelf.digest, initial.digest);
      final row = (await db.query('tb_books')).single;
      expect(coverGets, 2);
      expect(
        await File("${temp.path}/${row['cover_path']}").readAsBytes(),
        cover,
      );
      final path = row['file_path'] as String;
      final target = bookFile(books, path);
      expect(await target.exists(), false);
      expect(reads, [null]);
      truncate = true;
      await expectLater(
        receiver.downloadBook(books, path),
        throwsA(isA<VaultFailure>()),
      );
      expect(await target.exists(), false);
      truncate = false;
      final restored = await PasswordCipher.restore(other.deviceKeys());
      addTearDown(restored.dispose);
      final restarted = Vault(dav, dir, restored.call);
      final progress = <int>[];
      await restarted.downloadBook(
        books,
        path,
        progress: (done, total) => progress.add(done),
      );
      expect(coverGets, 2);
      expect(progress.first, Vault.chunkSize);
      expect(progress.last, await source.length());
      expect(await sha256.bind(target.openRead()).first, hash);
      const stride = Vault.chunkSize + 60;
      expect(reads, [null, null, 'bytes=$stride-']);
      expect(writes, hasLength(1));
      final name = writes.single.split('/').last;
      final length = await File('${temp.path}/$name').length();
      expect(length, await source.length() + (size + 1) * 60);
      badRange = true;
      await expectLater(
        dav.openBook(name, length, offset: stride, tag: '"original"'),
        throwsA(isA<VaultFailure>()),
      );
      badRange = false;
      rejectRange = true;
      final again = await dav.openBook(
        name,
        length,
        offset: stride,
        tag: '"original"',
      );
      expect(again.offset, 0);
      await again.body.drain<void>();
    },
    timeout: const Timeout(Duration(minutes: 5)),
    skip: Platform.environment['ANX_TEST_HTTPS'] != '1'
        ? 'Requires OpenSSL with -addext and local loopback'
        : false,
  );
}
