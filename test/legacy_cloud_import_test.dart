import 'dart:convert';
import 'dart:io';

import 'package:anx_reader/service/backup/legacy_webdav.dart';
import 'package:anx_reader/service/backup/local_backup.dart';
import 'package:anx_reader/service/vault/transport.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'local_backup_test.dart' show library, addBook, now;
import 'support/vault_tls.dart';

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  test(
    'reject paths outside original books or covers and HTTP for saved accounts',
    () {
      for (final name in [
        'file/../pwd.epub',
        '../x.pdf',
        'file/x.exe',
        'cover/x.epub',
        'file/..%2Ftest.pdf',
        'https://other.invalid/x.pdf',
        r'file\..\x.pdf',
      ]) {
        expect(legacyAsset(name, cover: false), isNull);
      }
      expect(
        legacyAsset(
          '/data/user/0/com.anxcye.anx_reader/app_flutter/file/book.epub',
          cover: false,
        ),
        'file/book.epub',
      );
      expect(
        () => LegacyWebDav('http://example.invalid', 'u', 'p'),
        throwsA(isA<VaultFailure>()),
      );
      expect(
        () => LegacyWebDav('https://example.invalid?token=x', 'u', 'p'),
        throwsA(isA<VaultFailure>()),
      );
    },
  );

  test('temporary HTTP needs fresh consent for LAN and public hosts', () async {
    final prompts = <String>[];
    Future<LegacyWebDav?> open(String url, {bool? answer = true}) =>
        LegacyWebDav.openTemporary(
          url,
          'reader',
          'temporary',
          confirmHttp: (origin) async {
            prompts.add(origin);
            return answer;
          },
        );

    for (final url in [
      'ftp://example.org',
      'http://',
      'http://user:password@example.org',
      'http://example.org?token=x',
      'http://example.org#fragment',
    ]) {
      await expectLater(open(url), throwsA(isA<VaultFailure>()));
    }
    (await open('https://example.org/dav'))!.close();
    expect(prompts, isEmpty);
    for (final origin in [
      'http://192.168.1.2:8080',
      'http://[fd00::1]',
      'http://example.org',
      'http://dav.jianguoyun.com',
    ]) {
      final url = ' ${origin.replaceFirst('http:', 'HTTP:')}/ ';
      (await open(url))!.close();
      expect(await open(url, answer: false), isNull);
      expect(await open(url, answer: null), isNull);
      expect(prompts, [origin, origin, origin]);
      prompts.clear();
    }
  });

  test(
    'confirmed HTTP reads a shelf and follows only same-origin HTTP downloads',
    () async {
      final tmp = await Directory.systemTemp.createTemp('original-http-');
      addTearDown(() => tmp.delete(recursive: true));
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final origin = 'http://127.0.0.1:${server.port}';
      final calls = <String>[];
      var location = 'download.txt';
      server.listen((request) async {
        final path = request.uri.path;
        calls.add('${request.method} $path');
        expect(request.headers.value('authorization'), isNotEmpty);
        await request.drain<void>();
        final response = request.response;
        if (request.method == 'PROPFIND') {
          response.statusCode = 207;
          response.write(
            '<multistatus><response><href>/dav/anx/database7.db</href></response></multistatus>',
          );
        } else if (path.endsWith('/book.txt')) {
          response.statusCode = 302;
          response.headers.set('location', location);
        } else {
          response.write('sample');
        }
        await response.close();
      });
      var prompts = 0;
      final source = (await LegacyWebDav.openTemporary(
        '$origin/dav/anx/',
        'reader',
        'temporary',
        confirmHttp: (target) async {
          prompts++;
          expect(target, origin);
          expect(calls, isEmpty);
          return true;
        },
      ))!;
      addTearDown(source.close);
      expect(await source.databases(), ['database7.db']);
      final target = File('${tmp.path}/book.txt');
      Future<bool> download() =>
          source.asset('file/book.txt', target, cover: false);
      expect(await download(), isTrue);
      expect(await target.readAsString(), 'sample');
      location = 'http://localhost:${server.port}/other';
      await expectLater(download(), throwsA(isA<VaultFailure>()));
      source.close();
      await expectLater(download(), throwsA(isA<VaultFailure>()));
      expect(prompts, 1);
      expect(calls, [
        'PROPFIND /dav/anx/',
        'GET /dav/anx/data/file/book.txt',
        'GET /dav/anx/data/file/download.txt',
        'GET /dav/anx/data/file/book.txt',
      ]);
    },
  );

  group('read-only Anx WebDAV migration', () {
    late Directory tmp;
    late LocalBackup old, local;
    late LegacyWebDav source;
    late LegacyWebDav Function(String) connect;
    final calls = <String>[];
    final files = <String, List<int>>{};
    int? error;
    const root = '/dav/anx/';
    Future<void> snapshot(String name) async {
      final out = File('${tmp.path}/$name');
      await old.db.rawQuery('VACUUM INTO ?', [out.path]);
      files[name] = await out.readAsBytes();
    }

    Future<void> clean() async {
      expect(
        await local.root
            .list()
            .where((e) => e.path.contains('.anx-transfer-'))
            .toList(),
        isEmpty,
      );
    }

    setUp(() async {
      files.clear();
      calls.clear();
      error = null;
      tmp = await Directory.systemTemp.createTemp('original-import-');
      addTearDown(() => tmp.delete(recursive: true));
      old = await library(tmp, 'old');
      local = await library(tmp, 'new');
      final (server, trust) = await vaultTls(tmp);
      server.listen((r) async {
        final url = r.uri.pathSegments.join('/');
        final path = '/$url';
        calls.add('${r.method} $path');
        expect(path, startsWith(root));
        expect(r.method, anyOf('PROPFIND', 'GET'));
        expect(r.headers.value('authorization'), isNotEmpty);
        await r.drain<void>();
        final response = r.response;
        if (error != null) {
          response.statusCode = error!;
        } else if (r.method == 'PROPFIND') {
          expect(path, root);
          expect(r.headers.value('depth'), '1');
          response.statusCode = 207;
          response.write('<d:multistatus xmlns:d="DAV:">');
          for (final name in [
            '${root}database7.db',
            'database2.db',
            '/unrelated/database99.db',
            '${root}prefs.json',
            '${root}database10.db',
            '${root}databaseevil.db',
            '${root}data/',
          ]) {
            response.write('<d:response><d:href>$name</d:href></d:response>');
          }
          response.write('</d:multistatus>');
        } else {
          final content = files[path.substring(root.length)];
          if (content == null) {
            response.statusCode = 404;
          } else {
            response.contentLength = content.length;
            response.add(content);
          }
        }
        await response.close();
      });
      connect = (mount) => LegacyWebDav(
        'https://127.0.0.1:${server.port}$mount',
        'example',
        'test',
        context: trust,
      );
      source = connect('/dav');
      addTearDown(source.close);
    });

    test('preview, selection, deduplication, notes, progress, cover, folders and tags', () async {
      final folder = await old.db.insert('tb_groups', {
        'name': 'Science',
        'parent_id': 0,
      });
      await old.db.insert('tb_groups', {'name': 'Unselected', 'parent_id': 0});
      const title = '合成 #1';
      final id = await addBook(old, title, folder: folder);
      await addBook(old, 'not selected');
      await addBook(old, 'absent', missing: true);
      await addBook(old, 'changed');
      final deleted = await addBook(old, 'deleted');
      await old.db.update(
        'tb_books',
        {'is_deleted': 1},
        where: 'id=?',
        whereArgs: [deleted],
      );
      await old.db.insert('tb_books', {
        'title': 'bad',
        'file_path': 'file/../auth.epub',
        'is_deleted': 0,
      });
      final bytes = utf8.encode(title);
      await old.db.update(
        'tb_books',
        {
          'cover_path': 'cover/item.png',
          'file_md5': md5.convert(bytes).toString(),
        },
        where: 'id=? OR title=?',
        whereArgs: [id, 'changed'],
      );
      for (final book in [id, 2, 3, 4, deleted]) {
        await old.db.insert('tb_notes', {
          'book_id': book,
          'content': 'quote',
          'reader_note': 'private thought',
          'type': 'highlight',
          'cfi': 'epubcfi(/6/2)',
          'color': 'abc123',
          'create_time': now,
          'update_time': now,
        });
      }
      await old.db.insert('tb_notes', {
        'book_id': id,
        'type': 'custom-engine',
        'cfi': 'unsupported',
      });
      await old.db.insert('tb_reading_time', {
        'book_id': id,
        'date': now,
        'reading_time': 123,
      });
      final tag = await old.db.insert('tb_styles', {
        'font_size': 1,
        'font_family': 'science',
      });
      await old.db.insert('tb_styles', {
        'font_size': 2,
        'line_height': id,
        'letter_spacing': tag,
      });
      await old.db.insert('tb_styles', {
        'font_size': 11,
        'font_family': 'engine font',
      });
      await old.db.execute('CREATE TABLE private_data(key TEXT)');
      await old.db.insert('private_data', {'key': 'never copy'});
      await snapshot('database7.db');
      files['data/file/$title.epub'] = bytes;
      files['data/file/changed.epub'] = [1, 2, 3];
      files['data/cover/item.png'] = image.encodePng(
        image.Image(width: 2, height: 3),
      );
      final existing = await addBook(local, 'original local');
      expect(existing, id);
      expect(await source.databases(), [
        'database10.db',
        'database7.db',
        'database2.db',
      ]);
      final plan = await OriginalLibrary.read(local, source, 'database7.db');
      expect(plan.skipped, 1);
      expect(plan.skippedNotes, 1);
      expect(plan.books, hasLength(4));
      expect(plan.books.first.notes, 1);
      expect(calls, ['PROPFIND $root', 'GET ${root}database7.db']);
      expect(await local.db.query('tb_books'), hasLength(1));
      await clean();
      final result = await plan.merge({id, 3, 4});
      expect(result.addedBooks, 1);
      expect(result.addedNotes, 1);
      expect(result.missing, 1);
      expect(result.mismatched, 1);
      expect(
        calls.where((s) => s.contains('selected') || s.contains('deleted')),
        isEmpty,
      );
      final row = (await local.db.query(
        'tb_books',
        where: 'title=?',
        whereArgs: [title],
      )).single;
      expect(row['id'], isNot(id));
      expect(row['last_read_position'], 'pos');
      expect(row['group_id'], greaterThan(0));
      expect(await local.covers.list().toList(), hasLength(1));
      expect(await local.db.query('tb_groups'), hasLength(2));
      expect(await local.db.query('tb_styles'), hasLength(2));
      expect(
        await local.db.query('sqlite_master', where: "name='private_data'"),
        isEmpty,
      );
      final note = (await local.db.query('tb_notes')).single;
      expect(note['book_id'], row['id']);
      expect(note['reader_note'], 'private thought');
      expect(
        (await local.db.query('tb_reading_time')).single['reading_time'],
        123,
      );
      await local.db.update('tb_notes', {'reader_note': 'my local edit'});
      await local.db.update(
        'tb_books',
        {'title': 'new name', 'reading_percentage': .7},
        where: 'id=?',
        whereArgs: [row['id']],
      );
      final again = await plan.merge({id});
      expect(again.reused, 1);
      expect(again.existing, 1);
      expect(again.addedBooks, 0);
      expect(again.addedNotes, 0);
      expect(
        (await local.db.query('tb_notes')).single['reader_note'],
        'my local edit',
      );
      expect((await local.db.query('tb_books')).last['reading_percentage'], .7);
      expect(await local.books.list().toList(), hasLength(2));
      expect(await local.db.query('tb_styles'), hasLength(2));
      await clean();
    });

    test(
      'missing remote book can contribute notes only to a verified local copy',
      () async {
        final id = await addBook(old, 'same name');
        await old.db.insert('tb_notes', {
          'book_id': id,
          'content': 'old note',
          'type': 'highlight',
          'cfi': 'epubcfi(/6/2)',
          'create_time': now,
          'update_time': now,
        });
        final digest = md5.convert(utf8.encode('same name')).toString();
        await old.db.update('tb_books', {'file_md5': digest});
        await snapshot('database7.db');
        final localId = await addBook(local, 'same name');
        final localFile = File('${local.books.path}/same name.epub');
        await localFile.writeAsString('different edition');
        await local.db.update('tb_books', {'file_md5': digest});
        final plan = await OriginalLibrary.read(local, source, 'database7.db');
        await expectLater(plan.merge({id}), throwsA(isA<VaultFailure>()));
        expect(await local.db.query('tb_notes'), isEmpty);
        await localFile.writeAsString('same name');
        calls.clear();
        final res = await plan.merge({id});
        expect(res.addedBooks, 0);
        expect(res.reused, 1);
        expect(res.addedNotes, 1);
        expect(calls, isEmpty);
        expect((await local.db.query('tb_notes')).single['book_id'], localId);
        expect(await localFile.readAsString(), 'same name');
        await clean();
      },
    );

    test('older schema and explicit /anx/ mount work without styles or reader_note', () async {
      final db = await databaseFactoryFfi.openDatabase('${tmp.path}/early');
      await db.execute(
        'CREATE TABLE tb_books(id INTEGER,title TEXT,file_path TEXT,last_read_position TEXT)',
      );
      await db.execute(
        'CREATE TABLE tb_notes(book_id INTEGER,cfi TEXT,content TEXT)',
      );
      await db.insert('tb_books', {
        'id': 10,
        'title': 'Early',
        'file_path': 'file/early.txt',
        'last_read_position': 'old',
      });
      await db.insert('tb_notes', {
        'book_id': 10,
        'cfi': 'position',
        'content': 'quote',
      });
      final path = db.path;
      await db.close();
      files['database2.db'] = await File(path).readAsBytes();
      files['data/file/early.txt'] = utf8.encode('early');
      final nested = connect('/dav/anx/');
      addTearDown(nested.close);
      await nested.databases();
      final plan = await OriginalLibrary.read(local, nested, 'database2.db');
      expect(plan.books.single.notes, 1);
      final res = await plan.merge(
        {10},
        includeNotes: false,
        includeProgress: false,
      );
      expect(res.addedNotes, 0);
      expect(
        (await local.db.query('tb_books')).single['last_read_position'],
        '',
      );
      expect((await plan.merge({10})).addedNotes, 1);
      expect((await local.db.query('tb_notes')).single['content'], 'quote');
      await clean();
    });

    test('aborted downloads, invalid databases and SQL failures leave no changes or temporary files', () async {
      final id = await addBook(old, 'safe');
      await snapshot('database7.db');
      files['data/file/safe.epub'] = utf8.encode('safe');
      files['database10.db'] = utf8.encode('wrong file');
      await expectLater(
        OriginalLibrary.read(local, source, 'database10.db'),
        throwsA(isA<VaultFailure>()),
      );
      final plan = await OriginalLibrary.read(local, source, 'database7.db');
      await local.db.execute(
        "CREATE TRIGGER fail BEFORE INSERT ON tb_books BEGIN SELECT RAISE(ABORT,'fake disk error'); END",
      );
      await expectLater(plan.merge({id}), throwsA(isA<DatabaseException>()));
      await local.db.execute('DROP TRIGGER fail');
      await expectLater(
        plan.merge({id}, progress: (_, _) => source.close()),
        throwsA(isA<VaultFailure>()),
      );
      expect(await local.db.query('tb_books'), isEmpty);
      expect(await local.books.list().toList(), isEmpty);
      await clean();
    });

    test(
      'authentication failures and rate limits have no write fallback',
      () async {
        error = 401;
        await expectLater(
          source.databases(),
          throwsA(isA<DavAuthorizationFailure>()),
        );
        error = 429;
        await expectLater(source.databases(), throwsA(isA<VaultRetry>()));
        expect(calls, ['PROPFIND $root', 'PROPFIND $root']);
      },
    );
  }, skip: Platform.environment['ANX_TEST_HTTPS'] != '1');
}
