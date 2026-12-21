import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/service/ai/privacy.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:anx_reader/dao/database.dart';
import 'package:anx_reader/models/book.dart';
import 'package:anx_reader/service/convert_to_epub/pdf/config.dart';
import 'package:anx_reader/service/convert_to_epub/pdf/conversion_client.dart';
import 'package:anx_reader/service/convert_to_epub/pdf/convert_from_pdf.dart';
import 'package:anx_reader/service/convert_to_epub/pdf/marker_epub.dart';
import 'package:anx_reader/service/local_library/files.dart';
import 'package:anx_reader/service/vault/vault_cipher.dart';
import 'package:archive/archive_io.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:xml/xml.dart';

import 'ai_permissions.dart';

const _png =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';
const _pdf = '%PDF-1.4\nsynthetic-pdf-contents\n%%EOF';
const _marker = {
  'success': true,
  'format': 'html',
  'output': '''<html><body><div><h1>第一章 &amp; 示例</h1><p>测试<strong>重排</strong> <em>inline</em></p>
<img src="../figure.png" alt="图一"><img src="https://never.invalid/tracker.png">
<a href="javascript:bad()">链接</a><script>secretScript()</script><style>badStyle</style>
<h2>下一章</h2><table><tr><td colspan="2" onmouseover="bad()">唯一末段</td></tr></table></div></body></html>''',
  'images': {'../figure.png': _png},
};

class _CloudAdapter implements HttpClientAdapter {
  final List<RequestOptions> requests = [];
  bool crossOrigin = false;
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? body,
    Future<void>? cancel,
  ) async {
    await body?.drain<void>();
    requests.add(options);
    return ResponseBody.fromString(
      jsonEncode(switch (requests.length) {
        1 => {
          'success': true,
          'request_check_url': crossOrigin
              ? 'https://example.invalid/api/v1/convert/12'
              : '${ConversionConfig.cloudUrl}/12',
        },
        2 => {
          'success': true,
          'status': 'complete',
          'result_url': 'https://files.example.invalid/result?sig=abc',
        },
        _ => {'html': _marker['output'], 'images': _marker['images']},
      }),
      200,
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  late Directory root, books, covers;
  late File pdf;
  late Database db;
  late Book source;
  late HttpServer server;
  late CancelToken cancel;
  late Future<void> Function(HttpResponse response) reply;
  late List<String> bodies, paths;
  late List<String?> credentials;
  late List<String> progress;

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'aiPrivacy': privacyFixture({AiExtra.pdf}),
    });
    await Prefs().initPrefs();
    sqfliteFfiInit();
    db = await databaseFactoryFfiNoIsolate.openDatabase(inMemoryDatabasePath);
    await db.execute(createBookSQL);
    await db.execute('ALTER TABLE tb_books ADD COLUMN rating REAL');
    await db.execute('ALTER TABLE tb_books ADD COLUMN group_id INTEGER');
    await db.execute('ALTER TABLE tb_books ADD COLUMN file_md5 TEXT');
    root = await Directory.systemTemp.createTemp('anx-pdf-test-');
    books = await Directory('${root.path}/file').create();
    covers = await Directory('${root.path}/cover').create();
    source = Book.mock().copyWith(
      title: '书 & <名字>',
      author: '李 & 张',
      filePath: 'file/private-name.PDF',
      coverPath: 'cover/source.png',
      groupId: 21,
      lastReadPosition: 'private-cfi',
      description: 'private-notes',
    );
    pdf = await File('${root.path}/${source.filePath}').writeAsString(_pdf);
    await File('${covers.path}/source.png').writeAsBytes(base64Decode(_png));
    await db.insert('tb_books', {'id': source.id, ...source.toMap()});
    cancel = CancelToken();
    paths = [];
    bodies = [];
    credentials = [];
    progress = [];
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    reply = (response) async => response.write(jsonEncode(_marker));
    server.listen((request) async {
      final data = await request.expand((e) => e).toList();
      bodies.add(latin1.decode(data));
      paths.add(request.uri.path);
      credentials.add(request.headers.value('authorization'));
      await reply(request.response);
      await request.response.close();
    });
  });
  tearDown(() async {
    await server.close(force: true);
    await db.close();
    await root.delete(recursive: true);
  });

  Future<bool> convert({
    ConversionService service = ConversionService.marker,
    PdfSource? inspected,
  }) async {
    final input = inspected ?? await PdfSource.inspect(source, books);
    return input.convert(
      config: ConversionConfig(
        service: service,
        address:
            'http://127.0.0.1:${server.port}${service == ConversionService.epub ? "/epub" : ""}',
        apiKey: 'test-key',
      ),
      db: db,
      temp: root,
      covers: covers,
      cancel: cancel,
      progress: (s, p) => progress.add(s),
      onCommit: () => progress.add('commit'),
    );
  }

  Future<void> checkUntouched() async {
    expect(await db.query('tb_books'), [
      {'id': source.id, ...source.toMap()},
    ]);
    expect(await pdf.readAsString(), _pdf);
    expect(books.listSync(), hasLength(1));
    expect(covers.listSync(), hasLength(1));
    expect(root.listSync(), hasLength(2));
    expect(progress, isNot(contains('commit')));
  }

  test(
    'book privacy blocks conversion before uploading any PDF bytes',
    () async {
      await Prefs().saveAiBookRule(
        AiData.bookText,
        AiBookRule(blacklist: {source.privacyKey}, uses: {AiExtra.pdf}),
      );
      await expectLater(convert(), throwsA(isA<AiPrivacyDenied>()));
      await Prefs().saveAiBookRule(AiData.bookText, const AiBookRule.basic());
      await expectLater(convert(), throwsA(isA<AiPrivacyDenied>()));
      await Prefs().saveAiPrivacy({});
      await expectLater(convert(), throwsA(isA<AiPrivacyDenied>()));
      expect(paths, isEmpty);
      await checkUntouched();
    },
  );

  test('Marker multipart sends only the PDF and generates a readable standalone EPUB with safe XHTML', () async {
    final before = await db.query('tb_books');
    expect(await convert(), isTrue);
    expect(paths, ['/marker/upload']);
    expect(credentials, ['Bearer test-key']);
    final body = bodies.single;
    expect(body, contains('name="file"; filename="document.pdf"'));
    expect(body, contains('application/pdf'));
    expect(body, contains(_pdf));
    expect(body, contains('name="output_format"\r\n\r\nhtml'));
    for (final private in [
      'private-name',
      'private-cfi',
      'private-notes',
      'test-key',
    ]) {
      expect(body, isNot(contains(private)));
    }
    expect(
      progress,
      containsAllInOrder(['正在上传 PDF', '正在生成 EPUB', '正在校验 EPUB', 'commit']),
    );
    final rows = await db.query('tb_books', orderBy: 'id');
    expect(rows, hasLength(2));
    expect(rows.first, before.single);
    expect(await pdf.readAsString(), _pdf);
    final newBook = Book.fromDb(rows.last);
    expect(newBook.title, '${source.title}（重排版）');
    expect(newBook.groupId, source.groupId);
    expect(newBook.author, source.author);
    expect(newBook.lastReadPosition, isEmpty);
    expect(newBook.readingPercentage, 0);
    expect(newBook.coverPath, isNot(source.coverPath));
    expect(
      await File('${root.path}/${newBook.coverPath}').readAsBytes(),
      base64Decode(_png),
    );
    final file = File('${root.path}/${newBook.filePath}');
    final archive = ZipDecoder().decodeBytes(
      await file.readAsBytes(),
      verify: true,
    );
    expect(archive.first.name, 'mimetype');
    expect(archive.first.compression, CompressionType.none);
    String part(String name) =>
        utf8.decode(archive.findFile('EPUB/$name')!.readBytes()!);
    for (final name in [
      'book.opf',
      'nav.xhtml',
      'chapter1.xhtml',
      'chapter2.xhtml',
    ]) {
      final content = part(name);
      expect(XmlDocument.parse(content).rootElement.name.local, isNotEmpty);
      for (final unsafe in [
        'secretScript',
        'badStyle',
        'javascript:',
        'never.invalid',
        'onmouseover',
        '../',
      ]) {
        expect(content, isNot(contains(unsafe)));
      }
    }
    expect(part('nav.xhtml'), contains('下一章'));
    expect(part('chapter1.xhtml'), contains('<strong>重排</strong>'));
    expect(part('chapter2.xhtml'), contains('<td colspan="2">唯一末段</td>'));
    expect(
      archive.findFile('EPUB/images/image0.png')!.readBytes(),
      base64Decode(_png),
    );
    if (Platform.environment['ANX_TEST_CONVERT_EPUB'] == '1') {
      await file.copy('.fvm/conversion-test.epub');
    }
    expect(await convert(), isFalse);
    expect(await db.query('tb_books'), hasLength(2));
    expect(books.listSync(), hasLength(2));
    expect(covers.listSync(), hasLength(2));
    expect(root.listSync(), hasLength(2));
  });

  test('protected PDF and artwork stay sealed after streaming a conversion and validating its EPUB', () async {
    final objects=LibraryObjects(root,await VaultCipher.temporary(),await VaultCipher.temporary());
    LibraryObjects.current=objects;
    addTearDown(objects.dispose);
    await pdf.storeBytes(utf8.encode(_pdf));
    await File('${covers.path}/source.png').storeBytes(base64Decode(_png));
    expect(await convert(),isTrue);
    expect(bodies.single,contains(_pdf));
    final row=(await db.query('tb_books',orderBy:'id')).last;
    final file=File('${root.path}/${row['file_path']}');
    final art=File('${root.path}/${row['cover_path']}');
    expect(await file.contentBytes(4),[80,75,3,4]);
    expect(await file.length(),greaterThan(await file.contentLength()));
    expect(await art.contentBytes(),base64Decode(_png));
    expect(await art.length(),greaterThan(await art.contentLength()));
    expect(root.listSync(),hasLength(2));
  });

  test('generic endpoint streams the unmodified EPUB and respects a concurrent folder move', () async {
    final reference = File('${root.path}/raw.epub');
    MarkerEpub('raw', 'author').write(_marker, reference, DateTime(2025));
    reply = (response) async {
      await db.update('tb_books', {
        'group_id': 33,
        'last_read_position': 'later',
      });
      await response.addStream(reference.openRead());
    };
    expect(await convert(service: ConversionService.epub), isTrue);
    expect(paths, ['/epub']);
    expect(bodies.single, contains('name="output_format"\r\n\r\nepub'));
    final rows = await db.query('tb_books', orderBy: 'id');
    expect(rows.first['last_read_position'], 'later');
    expect(rows.last['group_id'], 33);
    expect(
      await File('${root.path}/${rows.last['file_path']}').readAsBytes(),
      await reference.readAsBytes(),
    );
  });

  test('redirects, malformed EPUB, failed and empty OCR responses never write to the library', () async {
    reply = (response) async {
      response.statusCode = 307;
      response.headers.set(
        'Location',
        'http://127.0.0.1:${server.port}/tracker',
      );
    };
    await expectLater(convert(), throwsA(isA<ConversionFailure>()));
    expect(paths, ['/marker/upload']);
    reply = (response) async => response.write('not a book');
    await expectLater(
      convert(service: ConversionService.epub),
      throwsA(isA<ConversionFailure>()),
    );
    for (final invalid in [
      {'success': false},
      {'output': '<script>test()</script>'},
    ]) {
      reply = (response) async => response.write(jsonEncode(invalid));
      await expectLater(convert(), throwsA(isA<ConversionFailure>()));
    }
    await checkUntouched();
  });

  test(
    'scripts in an otherwise readable service EPUB are rejected before import',
    () async {
      final reference = File('${root.path}/raw.epub');
      MarkerEpub('raw', 'author').write(_marker, reference, DateTime(2025));
      final archive = ZipDecoder().decodeBytes(await reference.readAsBytes());
      await reference.delete();
      archive.add(
        ArchiveFile.string(
          'EPUB/chapter1.xhtml',
          '<html><body><p onclick="run()">content</p><script>run()</script></body></html>',
        ),
      );
      final payload = ZipEncoder().encodeBytes(archive);
      reply = (response) async => response.add(payload);
      await expectLater(
        convert(service: ConversionService.epub),
        throwsA(
          isA<ConversionFailure>().having(
            (e) => e.message,
            'active markup',
            contains('脚本'),
          ),
        ),
      );
      await checkUntouched();
    },
  );

  test(
    'a different PDF after preview or a pre-cancelled request sends zero bytes',
    () async {
      final preview = await PdfSource.inspect(source, books);
      await pdf.writeAsString('%PDF-1.7\nchanged');
      await expectLater(
        convert(inspected: preview),
        throwsA(isA<ConversionFailure>()),
      );
      await pdf.writeAsString(_pdf);
      cancel.cancel();
      await expectLater(convert(), throwsA(isA<DioException>()));
      expect(paths, isEmpty);
      await checkUntouched();
    },
  );

  test('revoking book text cancels an in-flight PDF transfer', () async {
    reply = (response) async {
      await Prefs().saveAiPrivacy({});
      response.write(jsonEncode(_marker));
    };
    await expectLater(convert(), throwsA(isA<AiPrivacyDenied>()));
    expect(cancel.isCancelled, isTrue);
    await checkUntouched();
  });

  test('cancel while waiting for the service prevents import', () async {
    reply = (response) async {
      cancel.cancel();
      response.write(jsonEncode(_marker));
    };
    await expectLater(convert(), throwsA(isA<DioException>()));
    expect(paths, hasLength(1));
    await checkUntouched();
  });

  test(
    'missing cover uses a separate fallback without changing source artwork',
    () async {
      await File('${root.path}/${source.coverPath}').delete();
      expect(await convert(), isTrue);
      final rows = await db.query('tb_books', orderBy: 'id');
      final added = Book.fromDb(rows.last);
      expect(added.coverPath, startsWith('cover/'));
      expect(added.coverPath, isNot(source.coverPath));
      expect(rows.first['cover_path'], source.coverPath);
      expect(covers.listSync(), isEmpty);
    },
  );

  test(
    'a source removed from the shelf mid-flight is never resurrected',
    () async {
      reply = (response) async {
        await db.update('tb_books', {'is_deleted': 1});
        response.write(jsonEncode(_marker));
      };
      await expectLater(convert(), throwsA(isA<ConversionFailure>()));
      expect((await db.query('tb_books')).single['is_deleted'], 1);
      expect(books.listSync(), hasLength(1));
      expect(progress, isNot(contains('commit')));
      expect(root.listSync(), hasLength(2));
    },
  );

  test('failed SQLite insert cleans up the new EPUB and cover', () async {
    await db.execute(
      "CREATE TRIGGER deny BEFORE INSERT ON tb_books BEGIN SELECT RAISE(ABORT, 'failure'); END",
    );
    await expectLater(convert(), throwsA(isA<DatabaseException>()));
    expect(progress.remove('commit'), isTrue);
    await checkUntouched();
  });

  test('Datalab checks same-origin status and downloads signed JSON without credentials', () async {
    final config = ConversionConfig(
      service: ConversionService.datalab,
      address: '',
      apiKey: 'cloud-secret',
    );
    final adapter = _CloudAdapter();
    Future<File> run() => ConversionClient(
      config,
      cancel,
      (_, _) {},
      client: Dio()..httpClientAdapter = adapter,
    ).run(pdf, root, 'book', 'author', DateTime(2025));
    adapter.crossOrigin = true;
    await expectLater(run(), throwsA(isA<ConversionFailure>()));
    expect(adapter.requests, hasLength(1));
    adapter.requests.clear();
    adapter.crossOrigin = false;
    final file = await run();
    expect(await file.exists(), isTrue);
    expect(adapter.requests.map((r) => r.method), ['POST', 'GET', 'GET']);
    expect(adapter.requests.map((r) => r.headers['X-API-Key']), [
      'cloud-secret',
      'cloud-secret',
      null,
    ]);
    expect(adapter.requests.last.uri.host, 'files.example.invalid');
    expect(adapter.requests.last.data, isNull);
  });
}
