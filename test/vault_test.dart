import 'package:anx_reader/dao/database.dart';
import 'package:anx_reader/service/reading/reading_session.dart';
import 'package:anx_reader/service/reading/evidence_report.dart';
import 'package:anx_reader/service/vault/key.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:anx_reader/service/vault/library.dart';
import 'package:anx_reader/service/vault/transport.dart';
import 'package:anx_reader/service/vault/vault.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:anx_reader/service/vault/vault_cipher.dart';

class Memory implements Store {
  final files = <String, Blob>{};
  final offsets = <int>[];
  int bookWrites = 0, requests = 0;
  int? breakAfter;
  bool corruptUpload = false;
  bool ignoreRange = false;
  @override
  Future<void> putBook(String name, File source) async {
    bookWrites++;
    final bytes = await source.readAsBytes();
    if (corruptUpload) bytes.last ^= 1;
    await put(name, bytes);
  }

  @override
  Future<BookResponse> openBook(
    String name,
    int length, {
    int offset = 0,
    String? tag,
  }) async {
    offsets.add(offset);
    final file = await get(name);
    if (file == null) throw VaultFailure('missing');
    if (ignoreRange || file.tag != tag) offset = 0;
    final cut = breakAfter;
    breakAfter = null;
    Stream<List<int>> read() async* {
      final data = file.bytes;
      final end = cut ?? data.length;
      for (int start = offset; start < end; start += 42753) {
        yield data.sublist(start, (start + 42753).clamp(0, end));
      }
      if (cut != null) throw const SocketException('disconnected');
    }

    return (offset: offset, tag: file.tag, body: read());
  }

  int probes = 0;
  bool cas = true;
  bool interrupt = false;
  Future<void> Function()? race;
  @override
  Future<bool> probe() async {
    probes++;
    return cas;
  }

  @override
  Future<List<String>> branches() async =>
      files.keys.where((s) => s.startsWith('branch-')).toList();
  @override
  Future<Blob?> get(String name) async {
    requests++;
    return files[name];
  }

  @override
  Future<bool> put(String name, List<int> bytes, {String? match}) async {
    if (name == 'head') {
      final f = race;
      race = null;
      await f?.call();
      if (interrupt) throw VaultFailure('disconnect');
    }
    if (files[name]?.tag != match) return false;
    files[name] = (bytes: bytes, tag: '"${token()}"');
    return true;
  }
}

Library note(String text) => {
  'note/1': (value: <String, dynamic>{'content': text}, file: null),
};
void main() {
  late Directory tmp;
  late Memory remote;
  late VaultCipher cipher;
  Vault device(String name) =>
      Vault(remote, Directory('${tmp.path}/$name'), cipher.call);
  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('vault-test-');
    remote = Memory();
    cipher = await VaultCipher.create(randomBytes(32));
  });
  tearDown(() async {
    cipher.dispose();
    await tmp.delete(recursive: true);
  });
  test('key checksum, wrong key, random padding and one combined authenticated batch', () async {
    final key = generateVaultKey();
    expect(parseVaultKey(key).length, 32);
    expect(() => parseVaultKey('short-password'), throwsA(isA<VaultFailure>()));
    expect(
      () => parseVaultKey(key.replaceRange(8, 9, key[8] == 'x' ? 'y' : 'x')),
      throwsA(isA<VaultFailure>()),
    );
    await device('a').run(
      upload: {
        ...note('x'),
        'progress/1': (value: <String, dynamic>{'position': '5'}, file: null),
      },
    );
    expect(remote.files.keys, ['head']);
    expect(remote.files['head']!.bytes.length, 4096 + 24 + 16);
    final bad = await VaultCipher.create(randomBytes(32));
    addTearDown(bad.dispose);
    final reader = Vault(remote, Directory('${tmp.path}/wrong'), bad.call);
    await expectLater(reader.run(upload: note('wrong key')), throwsA(anything));
    expect(await File('${tmp.path}/wrong/state').exists(), false);
    final bytes = remote.files['head']!.bytes;
    bytes[bytes.length - 17] ^= 1;
    await expectLater(device('a').run(), throwsA(anything));
  });
  test(
    'libsodium combined mode vector, copied key and authenticated context',
    () async {
      final key = Uint8List(32);
      final c = await VaultCipher.create(key);
      key.fillRange(0, 32, 1);
      final nonce = Uint8List(24);
      final data = await c.call(
        true,
        utf8.encode('test'),
        nonce,
        utf8.encode('anx-vault/v1/head'),
      );
      expect(base64.encode(data), 'DPvl/R8HBRRFoOg7JZLwHpwMcWE=');
      await expectLater(
        c.call(false, data, nonce, utf8.encode('other')),
        throwsA(anything),
      );
      c.dispose();
    },
  );
  test('direct first sync, 412 reread, concurrent tips, dedup, tombstone, rollback', () async {
    final a = device('a'), b = device('b');
    await a.run(upload: note('first private note'));
    final old = remote.files['head']!;
    expect((await b.run(upload: {})).count, 1);
    remote.race = () async {
      await a.run(upload: note('a'));
    };
    final merged = await b.run(upload: note('b'));
    expect(merged.count, 3);
    expect(merged.conflicts, 1);
    expect((await a.run(upload: note('a'))).digest, merged.digest);
    final removed = await a.run(upload: {});
    expect(removed.count, 4);
    expect(removed.conflicts, 1);
    remote.files['head'] = old;
    await expectLater(a.run(), throwsA(isA<VaultFailure>()));
    expect(remote.files['head'], old);
  });
  test('immutable branches and rollback even when another branch includes the events', () async {
    remote.cas = false;
    final a = device('a');
    await a.run(upload: note('one'));
    final old = remote.files.keys.single;
    await a.run(upload: note('two'));
    expect(remote.files.length, 2);
    remote.files.remove(old);
    await expectLater(a.run(), throwsA(isA<VaultFailure>()));
  });
  test(
    'interrupted commit, retry, single file and no repeated readback',
    () async {
      final file = File('${tmp.path}/book.epub');
      final bytes = Uint8List(Vault.chunkSize + 45);
      final hash = sha256.convert(bytes);
      await file.writeAsBytes(bytes);
      final Library library = {
        'book/$hash': (
          value: <String, dynamic>{
            'size': bytes.length,
            'title': 'private book',
          },
          file: file,
        ),
      };
      final a = device('a');
      remote.interrupt = true;
      await expectLater(a.run(upload: library), throwsA(isA<VaultFailure>()));
      expect(remote.files.length, 1);
      remote.interrupt = false;
      final r = await a.run(upload: library);
      expect(r.count, 1);
      expect(remote.files.length, 2);
      for (final blob in remote.files.values) {
        expect(latin1.decode(blob.bytes), isNot(contains('private book')));
      }
      final b = device('b');
      expect((await b.run(upload: {})).digest, r.digest);
      expect(remote.offsets.length, 2);
      final probes = remote.probes;
      await a.run(upload: library);
      await b.run();
      expect(remote.probes, probes);
      expect(remote.offsets.length, 2);
      expect(remote.files.values.first.bytes.length, bytes.length + 80);
      expect(await Directory('${tmp.path}/a').list().length, 1);
    },
  );
  test(
    'failed readback cannot publish a damaged body or replace the prior object',
    () async {
      final file = await File('${tmp.path}/raw.pdf').writeAsString('content');
      final hash = await sha256.bind(file.openRead()).first;
      final Library library = {
        'book/$hash': (
          value: <String, dynamic>{'size': 7, 'title': 'T', 'format': '.pdf'},
          file: file,
        ),
      };
      remote.corruptUpload = true;
      await expectLater(
        device('a').run(upload: library),
        throwsA(isA<VaultFailure>()),
      );
      expect(remote.files.containsKey('head'), false);
      final original = remote.files.entries.single;
      remote.corruptUpload = false;
      await device('a').run(upload: library);
      expect(remote.files.containsKey('head'), true);
      expect(remote.files[original.key], original.value);
      expect(remote.files.length, 3);
    },
  );

  test('a replaced file creates an independent edition, retaining the previous notes and remote object', () async {
    sqfliteFfiInit();
    final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    addTearDown(db.close);
    await db.execute(createBookSQL);
    await db.execute(createNoteSQL);
    await db.execute('ALTER TABLE tb_notes ADD COLUMN reader_note TEXT');
    await db.execute(createReadingTimeSQL);
    final dir = await Directory('${tmp.path}/file').create();
    final file = await File('${dir.path}/local.epub').writeAsString('original');
    await db.insert('tb_books', {
      'file_path': 'file/local.epub',
      'title': 'book',
      'is_deleted': 0,
      'last_read_position': 'original-position',
    });
    await db.insert('tb_notes', {
      'book_id': 1,
      'reader_note': 'private',
      'cfi': 'p1',
      'create_time': 't',
    });
    Future<Result> sync() async =>
        device('A').run(snapshot: await captureLibrary(db, dir));
    await sync();
    await file.writeAsString('new edition');
    final next = await sync();
    expect((await sync()).digest, next.digest);
    final rows = await db.query('tb_books', orderBy: 'id');
    expect(rows, hasLength(2));
    expect(rows.first['last_read_position'], 'original-position');
    expect(rows.last['last_read_position'], '');
    expect((await db.query('tb_notes')).single['book_id'], rows.first['id']);
    final old = rows.first['file_path'] as String;
    await device('A').downloadBook(dir, old);
    expect(await bookFile(dir, old).readAsString(), 'original');
    expect(await file.readAsString(), 'new edition');
    expect(remote.bookWrites, 2);
  });

  test('evidence survives encrypted transfer, cold restore and the wrong edition is kept separate', () async {
    sqfliteFfiInit();
    Future<Database> setup(String name) async {
      final db = await databaseFactoryFfi.openDatabase('${tmp.path}/$name.db');
      addTearDown(db.close);
      await db.execute(createBookSQL);
      await db.execute(createNoteSQL);
      await db.execute('ALTER TABLE tb_notes ADD COLUMN reader_note TEXT');
      await db.execute(createReadingTimeSQL);
      return db;
    }

    final a = await setup('alpha'), b = await setup('beta');
    final dirA = await Directory('${tmp.path}/files-alpha').create();
    final dirB = await Directory('${tmp.path}/files-beta').create();
    await File('${dirA.path}/sample.epub').writeAsString('original');
    await a.insert('tb_books', {
      'title': 'Same title',
      'file_path': 'file/sample.epub',
      'is_deleted': 0,
    });
    final hash = sha256.convert(utf8.encode('original')).toString();
    final quote = SourceRange(hash, 0, 'excerpt', 'cfi1', 0, 7, total: 7);
    final report = EvidenceReport(
      version: hash,
      scope: 'book',
      order: [0, 1],
      recipient: 'model',
      created: 42,
      ledger: const [
        Coverage(0, 0, 7, 7, null),
        Coverage(1, 0, 0, null, 'noTextLayer', page: 2),
      ],
      items: [
        Evidence(EvidenceKind.evidence, 'private-evidence-sentinel', quote),
      ],
    );
    await EvidenceStore.save(a, report);
    final first = await device('a')
        .run(snapshot: await captureLibrary(a, dirA));
    expect(
      remote.files.values.any(
        (blob) =>
            latin1.decode(blob.bytes).contains('private-evidence-sentinel'),
      ),
      false,
    );
    final second = await device('b')
        .run(snapshot: await captureLibrary(b, dirB));
    expect(first.digest, second.digest);
    expect(await dirB.list().toList(), isEmpty);
    final received = (await EvidenceStore.list(b, hash)).single;
    expect(received.complete, false);
    expect(received.markdown, report.markdown);
    expect(
      await EvidenceStore.list(
        b,
        sha256.convert(utf8.encode('other')).toString(),
      ),
      isEmpty,
    );
    expect(
      (await device('b').run(snapshot: await captureLibrary(b, dirB))).digest,
      first.digest,
    );
    expect(remote.bookWrites, 1);
  });

  test('direct sync merges real books, notes, progress and reports in both directions', () async {
    sqfliteFfiInit();
    Future<Database> setupDb(String device) async {
      final db = await databaseFactoryFfi.openDatabase(
        '${tmp.path}/$device.db',
      );
      addTearDown(db.close);
      await db.execute(createBookSQL);
      await db.execute(createNoteSQL);
      await db.execute('ALTER TABLE tb_notes ADD COLUMN reader_note TEXT');
      await db.execute(createReadingTimeSQL);
      return db;
    }

    final a = await setupDb('a'), b = await setupDb('b');
    final filesA = await Directory('${tmp.path}/A-file').create();
    final filesB = await Directory('${tmp.path}/B-file').create();
    Future<Result> syncA() async =>
        device('a').run(snapshot: await captureLibrary(a, filesA));
    Future<Result> syncB() async =>
        device('b').run(snapshot: await captureLibrary(b, filesB));
    expect((await syncB()).count, 0);
    await File('${filesA.path}/original.epub').writeAsString('book data');
    await a.insert('tb_books', {
      'id': 7,
      'title': 'Book',
      'author': 'Author',
      'file_path': 'file/original.epub',
      'is_deleted': 0,
      'reading_percentage': 0.5,
      'last_read_position': 'p1',
    });
    await a.insert('tb_notes', {
      'book_id': 7,
      'content': 'note',
      'cfi': '/1/2',
      'create_time': '2026-01-02',
      'reader_note': 'memo',
    });
    await a.insert('tb_reading_time', {
      'book_id': 7,
      'date': '2026-01-02',
      'reading_time': 31,
    });
    final first = await syncA();
    expect(first.count, 4);
    final blockName = remote.files.keys.firstWhere((s) => s != 'head');
    expect(remote.offsets, [0]);
    final stale = await captureLibrary(b, filesB);
    await b.insert('tb_books', {'id': 3, 'is_deleted': 1});
    await expectLater(
      device('b').run(snapshot: stale),
      throwsA(isA<VaultFailure>()),
    );
    expect(await filesB.list().toList(), isEmpty);
    expect((await syncB()).digest, first.digest);
    final book = (await b.query('tb_books', where: 'is_deleted=0')).single;
    expect(book['id'], isNot(7));
    expect(book['reading_percentage'], 0.5);
    expect((await b.query('tb_notes')).single['book_id'], book['id']);
    expect((await b.query('tb_reading_time')).single['reading_time'], 31);
    final path = book['file_path'] as String;
    final local = bookFile(filesB, path);
    expect(await local.exists(), false);
    expect((await syncB()).count, 4);
    expect(remote.offsets, [0]);
    final supplied = await File('${tmp.path}/different-name.epub')
        .writeAsString('book data');
    var restored = 0;
    for (final _ in [0, 1]) {
      expect(
        await fillCloudBook(b, filesB, supplied, onRestored: (_) => restored++),
        isTrue,
      );
    }
    expect(restored, 1);
    expect(await local.readAsString(), 'book data');
    expect((await syncB()).digest, first.digest);
    expect(
      (await b.query('tb_books', where: 'is_deleted=0')).single['id'],
      book['id'],
    );
    expect(remote.bookWrites, 1);
    await device('b').removeLocalBook(filesB, path, verifyRemote: false);
    final block = remote.files.remove(blockName)!;
    await expectLater(
      device('b').downloadBook(filesB, path),
      throwsA(isA<VaultFailure>()),
    );
    expect(await local.exists(), false);
    block.bytes[30] ^= 1;
    remote.files[blockName] = block;
    await expectLater(
      device('b').downloadBook(filesB, path),
      throwsA(anything),
    );
    expect(await local.exists(), false);
    block.bytes[30] ^= 1;
    await device('b').downloadBook(filesB, path);
    expect(await local.readAsString(), 'book data');
    final head = remote.files['head'];
    remote.files.remove(blockName);
    await expectLater(
      device('b').removeLocalBook(filesB, path, verifyRemote: true),
      throwsA(isA<VaultFailure>()),
    );
    expect(await local.exists(), true);
    remote.files[blockName] = block;
    final requests = remote.requests;
    await device('b').removeLocalBook(filesB, path, verifyRemote: false);
    expect(remote.requests, requests);
    expect(await local.exists(), false);
    expect((await syncB()).digest, first.digest);
    expect(remote.files['head'], head);
    expect(remote.files[blockName], block);
    expect(await local.exists(), false);
    expect((await b.query('tb_notes')).single['reader_note'], 'memo');
    remote.offsets.clear();
    await b.update('tb_notes', {'reader_note': 'updated'});
    await b.update('tb_books', {
      'last_read_position': 'p2',
    }, where: 'is_deleted=0');
    await b.update('tb_reading_time', {'reading_time': 45});
    expect((await syncB()).conflicts, 0);
    expect((await syncA()).conflicts, 0);
    expect((await a.query('tb_notes')).single['reader_note'], 'updated');
    expect((await a.query('tb_books')).single['last_read_position'], 'p2');
    expect((await a.query('tb_reading_time')).single['reading_time'], 45);
    final original = Uint8List.fromList(remote.files[blockName]!.bytes);
    await b.update('tb_books', {
      'title': 'Rename',
      'author': 'Edited',
    }, where: 'is_deleted=0');
    await syncB();
    await syncA();
    expect(remote.offsets, isEmpty);
    expect(remote.bookWrites, 1);
    expect((await a.query('tb_books')).single['title'], 'Rename');
    expect((await a.query('tb_books')).single['author'], 'Edited');
    expect(remote.files[blockName]!.bytes, original);
    expect(remote.files.keys, unorderedEquals(['head', blockName]));
    await device('b').downloadBook(filesB, path);
    expect(await local.readAsString(), 'book data');
    await device('b').removeLocalBook(filesB, path, verifyRemote: true);
    expect(await local.exists(), false);
    await a.update('tb_notes', {'reader_note': 'left'});
    await b.update('tb_notes', {'reader_note': 'right'});
    await syncA();
    expect((await syncB()).conflicts, 1);
    expect((await syncA()).conflicts, 1);
    expect((await a.query('tb_notes')).single['reader_note'], 'left');
    expect((await b.query('tb_notes')).single['reader_note'], 'right');
  });
  test('open only the selected book, resume after restart, reject tampering and handle ignored Range', () async {
    sqfliteFfiInit();
    final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    addTearDown(db.close);
    await db.execute(createBookSQL);
    await db.execute(createNoteSQL);
    await db.execute('ALTER TABLE tb_notes ADD COLUMN reader_note TEXT');
    await db.execute(createReadingTimeSQL);
    final files = await Directory('${tmp.path}/local').create();
    final library = <String, ({Json value, File? file})>{};
    for (var i = 0; i < 2; i++) {
      final file = File('${tmp.path}/source$i.pdf');
      final bytes = Uint8List(2 * Vault.chunkSize + 17);
      bytes[0] = i;
      bytes[Vault.chunkSize] = 50;
      bytes.last = 125;
      await file.writeAsBytes(bytes);
      library['book/${sha256.convert(bytes)}'] = (
        value: <String, dynamic>{
          'title': 'Book $i',
          'author': 'Author',
          'size': bytes.length,
          'format': '.pdf',
        },
        file: file,
      );
    }
    await device('a').run(upload: library);
    expect(remote.bookWrites, 2);
    remote.offsets.clear();
    await device('b').run(snapshot: await captureLibrary(db, files));
    final rows = await db.query('tb_books', orderBy: 'title');
    expect(rows.length, 2);
    expect(remote.offsets, isEmpty);
    final path = rows.first['file_path'] as String;
    final target = bookFile(files, path);
    final other = bookFile(files, rows.last['file_path'] as String);
    const stride = Vault.chunkSize + 40;
    Future<void> interrupt() async {
      remote.breakAfter = stride + 23;
      await expectLater(
        device('b').downloadBook(files, path),
        throwsA(isA<SocketException>()),
      );
      expect(await target.exists(), false);
    }

    await interrupt();
    await device('b').downloadBook(files, path);
    expect(remote.offsets, [0, stride]);
    expect(await other.exists(), false);
    expect(
      await sha256.bind(target.openRead()).first,
      await sha256.bind(library.values.first.file!.openRead()).first,
    );
    await device('b').removeLocalBook(files, path, verifyRemote: false);
    await interrupt();
    final partial = await Directory('${tmp.path}/b')
        .list()
        .where((f) => f.path.endsWith('.part'))
        .single;
    final edit = await File(partial.path).open(mode: FileMode.writeOnlyAppend);
    await edit.setPosition(0);
    await edit.writeByte(127);
    await edit.close();
    await expectLater(
      device('b').downloadBook(files, path),
      throwsA(isA<VaultFailure>()),
    );
    expect(await target.exists(), false);
    await interrupt();
    remote.ignoreRange = true;
    final starts = <int>[];
    await device('b')
        .downloadBook(files, path, progress: (done, total) => starts.add(done));
    expect(starts.first, 0);
    expect(remote.offsets.last, stride);
    expect(await other.exists(), false);
    expect(await target.length(), 2 * Vault.chunkSize + 17);
    await target.writeAsString('local replacement');
    await expectLater(
      device('b').removeLocalBook(files, path, verifyRemote: false),
      throwsA(isA<VaultFailure>()),
    );
    expect(await target.readAsString(), 'local replacement');
    final localOnly = await File('${files.path}/mine.pdf')
        .writeAsString('never synced');
    await expectLater(
      device('b').removeLocalBook(files, 'file/mine.pdf', verifyRemote: false),
      throwsA(isA<VaultFailure>()),
    );
    expect(await localOnly.exists(), true);
  });

  test(
    'first sync unions local-only events and deduplicates identical records',
    () async {
      for (final conditional in [true, false]) {
        remote = Memory()..cas = conditional;
        final a = device('a-$conditional'), b = device('b-$conditional');
        await a.run(upload: note('same'));
        final both = await b.run(
          upload: {
            ...note('same'),
            'progress/2': (
              value: <String, dynamic>{'position': '42'},
              file: null,
            ),
          },
        );
        expect(both.count, 2);
        expect(both.conflicts, 0);
        expect((await a.run(upload: note('same'))).digest, both.digest);
      }
    },
  );
  test(
    'exact ASCII passwords unlock across devices, wrong passwords cannot write',
    () async {
      Vault passwordVault(String name, String password) {
        final cipher = PasswordCipher(password);
        addTearDown(cipher.dispose);
        return Vault(remote, Directory('${tmp.path}/$name'), cipher.call);
      }

      const password = '!Vault-Test_1234!~';
      final a = passwordVault('a', password);
      final first = await a.run(upload: note('confidential'));
      final head = remote.files['head']!;
      final b = passwordVault('b', password);
      expect((await b.run(upload: {})).digest, first.digest);
      final bad = passwordVault('wrong', password.toLowerCase());
      await expectLater(
        bad.run(upload: note('overwrite')),
        throwsA(isA<VaultFailure>()),
      );
      expect(remote.files['head'], head);
      expect(await File('${tmp.path}/wrong/state').exists(), false);
      final changed = await a.run(upload: note('revision'));
      expect(
        (await passwordVault('b', password).run(upload: {})).digest,
        changed.digest,
      );
      final altered = Uint8List.fromList(remote.files['head']!.bytes);
      altered[29] ^= 1;
      remote.files['head'] = (bytes: altered, tag: '"altered"');
      await expectLater(b.run(), throwsA(isA<VaultFailure>()));
    },
  );
  test(
    'an existing generated root key still opens its original records',
    () async {
      final secret = generateVaultKey();
      final old = await VaultCipher.create(parseVaultKey(secret));
      addTearDown(old.dispose);
      final dir = Directory('${tmp.path}/same');
      final before = await Vault(
        remote,
        dir,
        old.call,
      ).run(upload: note('old'));
      final current = PasswordCipher(secret);
      addTearDown(current.dispose);
      final vault = Vault(remote, dir, current.call);
      expect((await vault.run(upload: note('old'))).digest, before.digest);
      expect((await vault.run(upload: note('new'))).count, 2);
      final fresh = PasswordCipher(secret);
      addTearDown(fresh.dispose);
      expect(
        (await Vault(
          remote,
          Directory('${tmp.path}/fresh'),
          fresh.call,
        ).run()).count,
        2,
      );
    },
  );
  test('Dart UTF-8 matches a native libsodium Argon2id vector', () async {
    // Native libsodium, salt 00..0f and a zero nonce with a visible ASCII password.
    final cipher = PasswordCipher('!Vault-Test_1234!~');
    addTearDown(cipher.dispose);
    final sealed = base64.decode(
      'QU5QAQABAgMEBQYHCAkKCwwNDg/jqnV0MMEQKCN6u/LtQsXKSsjiiA==',
    );
    final bytes = await cipher.call(
      false,
      sealed,
      Uint8List(24),
      utf8.encode('anx-vault/v1/head'),
    );
    expect(utf8.decode(bytes), 'test');
  });
  test(
    'DAV accepts HTTP or HTTPS directories without embedded credentials',
    () {
      for (final url in [
        'http://localhost/',
        'http://192.168.1.4:5244/dav',
        'HTTP://[fd00::1]:8080/dav/',
        'http://example.org/webdav/',
        'https://example.org/',
      ]) {
        DavStore(url, 'u', 'p').close();
      }
      for (final url in [
        'ftp://example.org',
        'http://',
        'http://user:pass@example.org',
        'http://example.org?token=x',
        'http://example.org#part',
        'https://example.org:65536/dav',
      ]) {
        expect(() => DavStore(url, 'u', 'p'), throwsA(isA<VaultFailure>()));
      }
      expect(
        () => DavStore('http://localhost/', 'a:b', 'p'),
        throwsA(isA<VaultFailure>()),
      );
      expect(strong('W/"x"'), isFalse);
      expect(strong('*'), isFalse);
    },
  );
}
