import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:anx_reader/service/local_library/files.dart';
import 'package:anx_reader/service/local_library/protection.dart';
import 'package:anx_reader/service/vault/key.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

const password = 'fixture-pass-123';

Future<LibraryProtection> libraryFixture(Directory root) async {
  final database = File('${root.path}/databases/app_database.db');
  await database.parent.create();
  final db = sqlite3.open(database.path);
  db.execute(
    "CREATE TABLE tb_books(id INTEGER PRIMARY KEY, title TEXT); INSERT INTO tb_books VALUES (1, 'my novel')",
  );
  db.userVersion = 7;
  db.close();
  await Directory('${root.path}/file').create();
  await Directory('${root.path}/cover').create();
  return LibraryProtection(root, database)..close();
}

void main() {
  late Directory root;
  late LibraryProtection library;
  late File book, cover;
  late PasswordCipher key;
  final bytes = Uint8List.fromList(List.generate(760006, (i) => i % 137));
  setUp(() async {
    root = await Directory.systemTemp.createTemp('local-library-');
    library = await libraryFixture(root);
    book = await File('${root.path}/file/book.pdf').writeAsBytes(bytes);
    cover = await File('${root.path}/cover/p.png')
        .writeAsString('cover contents');
    key = PasswordCipher(password);
  });
  tearDown(() async {
    key.dispose();
    library.close();
    await root.delete(recursive: true);
  });
  test(
    'opt-in, restart, authenticated range reads, decrypt and reopen',
    () async {
      await library.load();
      expect(library.configured, isFalse);
      expect(library.requiresUnlock, isFalse);
      await library.bind(key);
      key.forgetPassword();
      await library.request(key, true);
      expect(library.mode, LibraryMode.enable);
      expect(book.protectedContent, isFalse);
      expect(await cover.readAsString(), 'cover contents');
      library = LibraryProtection(root, library.database);
      await library.load();
      final wrong = PasswordCipher('wrong-password-2');
      addTearDown(wrong.dispose);
      await expectLater(
        library.open(wrong),
        throwsA(isA<VaultUnlockFailure>()),
      );
      expect(await book.readAsBytes(), bytes);
      await library.open(key);
      expect(library.mode, LibraryMode.protected);
      expect(book.protectedContent, isTrue);
      expect(await book.contentLength(), bytes.length);
      expect(book.displayLengthSync(), bytes.length);
      final boundary = 256 * 1024;
      expect(
        await book
            .openContent(boundary - 4, boundary + 7)
            .expand((e) => e)
            .toList(),
        bytes.sublist(boundary - 4, boundary + 7),
      );
      expect(await book.contentBytes(50), bytes.take(50));
      expect(utf8.decode(await cover.contentBytes()), 'cover contents');
      expect(await cover.readAsBytes(), isNot(utf8.encode('cover contents')));
      final newFile = File('${root.path}/file/large.epub');
      await newFile.storeBytes(bytes);
      expect(await newFile.contentBytes(), bytes);
      final copy = File('${root.path}/file/swapped.pdf');
      await book.copy(copy.path);
      await expectLater(copy.contentBytes(), throwsA(anything));
      await copy.delete();
      await library.request(key, false);
      library.close();
      final fresh = PasswordCipher(password);
      addTearDown(fresh.dispose);
      library = LibraryProtection(root, library.database);
      await library.load();
      await library.open(fresh);
      expect(library.mode, LibraryMode.plain);
      expect(await book.readAsBytes(), bytes);
      expect(await cover.readAsString(), 'cover contents');
      expect(await newFile.readAsBytes(), bytes);
    },
  );

  test('after each directory switch, re-read the receipt before committing and cleaning the old generation', () async {
    final journal = await Directory('${root.path}/vault-v1/${'a' * 64}')
        .create(recursive: true);
    final cache = await File('${journal.path}/read-${'B' * 24}.part')
        .writeAsString('partial original');
    final pending = await File('${journal.path}/upload-${'C' * 24}')
        .writeAsString('pending encrypted object');
    await library.bind(key);
    for (final protect in [true, false]) {
      await library.request(key, protect);
      if (!protect) library.close();
      await expectLater(
        library.open(
          key,
          status: (label, done, total) {
            if (label == '正在切换书库' && done == 1) throw StateError('terminated');
          },
        ),
        throwsStateError,
      );
      expect(library.mode.committing, isTrue);
      library = LibraryProtection(root, library.database);
      await library.load();
      final old = root.listSync().whereType<Directory>().singleWhere(
        (d) => d.path.endsWith('.old'),
      );
      final staged = await book.readAsBytes();
      await book.writeAsBytes(staged.sublist(0, staged.length - 1));
      await expectLater(library.open(key), throwsA(anything));
      expect(await old.exists(), isTrue);
      await book.writeAsBytes(staged);
      await library.open(key);
      expect(await old.exists(), isFalse);
      expect(library.encrypted, protect);
      expect(await book.contentBytes(), bytes);
      expect(utf8.decode(await cover.contentBytes()), 'cover contents');
      expect(await cache.exists(), isFalse);
      expect(await pending.readAsString(), 'pending encrypted object');
    }
  });

  test(
    'a missing state file cannot make a sealed database open as plain SQLite',
    () async {
      await library.bind(key);
      await library.request(key, true);
      await library.open(key);
      library.close();
      await File('${root.path}/library-key.v1').delete();
      final unbound = LibraryProtection(root, library.database);
      await unbound.load();
      await expectLater(unbound.checkPlainDatabase(), throwsA(anything));
    },
  );

  test('interrupted staging retains original files and can be retried or cancelled', () async {
    await library.bind(key);
    await library.request(key, true);
    await expectLater(
      library.open(
        key,
        status: (_, done, _) {
          if (done == 2) throw StateError('cancel');
        },
      ),
      throwsStateError,
    );
    expect(await cover.readAsString(), 'cover contents');
    expect(await book.readAsBytes(), bytes);
    expect(
      root.listSync(recursive: true).where((f) => f.path.endsWith('.new')),
      isEmpty,
    );
    await library.request(key, false);
    expect(library.requiresUnlock, isFalse);
    await library.request(key, true);
    await library.open(key);
    expect(await book.contentBytes(), bytes);
    final encrypted = await book.readAsBytes();
    encrypted[encrypted.length - 1] ^= 1;
    await book.writeAsBytes(encrypted);
    await expectLater(book.contentBytes(), throwsA(anything));
    await library.request(key, false);
    library.close();
    await expectLater(library.open(key), throwsA(anything));
    expect(await book.readAsBytes(), encrypted);
    expect(library.mode, LibraryMode.disable);
  });
}
