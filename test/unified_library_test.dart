import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:anx_reader/service/backup/backup_archive.dart';
import 'package:anx_reader/service/backup/local_backup.dart';
import 'package:anx_reader/service/book_player/book_player_server.dart';
import 'package:anx_reader/service/book_player/import_session.dart';
import 'package:anx_reader/service/convert_to_epub/create_epub.dart';
import 'package:anx_reader/service/convert_to_epub/section.dart';
import 'package:anx_reader/service/local_library/database.dart';
import 'package:anx_reader/service/local_library/files.dart';
import 'package:anx_reader/service/local_library/protection.dart';
import 'package:anx_reader/service/vault/key.dart';
import 'package:anx_reader/service/vault/book_object.dart';
import 'package:anx_reader/service/vault/session.dart';
import 'package:anx_reader/service/vault/vault.dart';
import 'package:anx_reader/service/vault/vault_cipher.dart';
import 'package:anx_reader/utils/book_metadata/epub_metadata.dart';
import 'package:anx_reader/utils/share_file.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shelf/shelf.dart' as shelf;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'local_backup_test.dart' show addBook, library, overwrite, merge;
import 'vault_session_test.dart' show TestStore;
import 'vault_test.dart' show Memory, note;

const _password = 'My-Library-Secret01';
const _account = VaultAccount.webdav(
  address: 'https://cloud.example.org/dav/',
  user: 'reader',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  late Directory tmp;
  late LocalBackup source;
  late LibraryProtection protection;
  late TestStore store;
  late Memory remote;
  late int calls;
  final sessions = <VaultSession>[];

  VaultSession device(LibraryProtection local) {
    final value = VaultSession(
      store,
      library: local,
      runner: (account, token, cipher, previous, existing) async {
        calls++;
        expect(account, _account);
        expect(token, 'cloud-token');
        return Vault(
          remote,
          Directory('${local.root.path}/sync'),
          cipher.call,
        ).run(
          upload: note('one record'),
          previousLocal: previous?.call,
          requireExisting: existing,
        );
      },
    );
    sessions.add(value);
    return value;
  }

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('unified-library-');
    addTearDown(() => tmp.delete(recursive: true));
    store = TestStore();
    remote = Memory();
    calls = 0;
    source = await library(tmp, 'source');
    await source.db.setVersion(7);
    await addBook(source, 'private_book');
    protection = LibraryProtection(source.root, File(source.db.path));
    await protection.load();
  });

  tearDown(() async {
    for (final s in sessions) {
      s.dispose();
    }
    sessions.clear();
    protection.close();
  });

  test('one unlocked master signs in, remembers only on request and survives cloud disconnect', () async {
    final first = device(protection);
    await first.initialize();
    expect(first.remember, isFalse);
    expect(first.configured, isFalse);
    await first.unlockMaster(_password);
    expect(first.hasMaster, isTrue);
    expect(first.unlocked, isFalse);
    expect(store.writes, 0);
    expect(protection.mode, LibraryMode.plain);
    expect(
      await first.synchronize(endpoint: _account, appToken: 'cloud-token'),
      isTrue,
      reason: first.message,
    );
    expect(store.writes, 0);
    expect(calls, 1);
    final before = remote.files['head'];
    expect(
      await first.synchronize(
        endpoint: _account,
        appToken: 'cloud-token',
        password: 'Wrong-Password01',
      ),
      isFalse,
    );
    expect(calls, 1);
    expect(first.message, contains('本机书库密钥记录未通过验证'));
    expect(first.message, isNot(contains('云端')));
    expect(remote.files['head'], before);
    expect(first.hasMaster, isTrue);
    await first.setRemember(true);
    expect(store.data, isNot(contains(_password)));
    expect(store.data, isNot(contains('cloud-token')));
    await first.unlockMaster(_password, protect: true);
    await source.db.close();
    protection = LibraryProtection(source.root, protection.database);
    await protection.load();
    final resumed = device(protection);
    await resumed.initialize();
    expect(resumed.hasMaster, isTrue);
    expect(resumed.unlocked, isTrue);
    await protection.open(resumed.master);
    expect(protection.encrypted, isTrue);
    expect(await resumed.synchronize(), isTrue, reason: resumed.message);
    await resumed.lock();
    expect(store.data, isNull);
    expect(resumed.unlocked, isFalse);
    expect(resumed.hasMaster, isTrue);
    expect(
      utf8.decode(
        await File('${source.books.path}/private_book.epub').contentBytes(),
      ),
      'private_book',
    );
    protection.close();
    final offline = device(protection);
    await offline.initialize();
    expect(offline.hasMaster, isFalse);
    await offline.unlockMaster(_password);
    await protection.open(offline.master);
    expect(offline.remember, isFalse);
  });

  test(
    'independently created libraries need a single unlock on later starts',
    () async {
      final other = PasswordCipher(_password);
      addTearDown(other.dispose);
      await Vault(
        remote,
        Directory('${tmp.path}/elsewhere'),
        other.call,
      ).run(upload: note('another device'));
      final oldFrame = await vaultFrame(other.call, 'other', [
        3,
        5,
      ], seal: true);
      final first = device(protection);
      await first.unlockMaster(_password);
      expect(
        await first.synchronize(endpoint: _account, appToken: 'cloud-token'),
        isFalse,
      );
      expect(first.needsPassword, isTrue);
      expect(first.message, contains('本机缺少解锁云端书库主目录所需的密钥'));
      expect(first.message, isNot(contains('未通过验证')));
      expect(
        await first.synchronize(
          endpoint: _account,
          appToken: 'cloud-token',
          password: _password,
        ),
        isTrue,
        reason: first.message,
      );
      expect(first.needsPassword, isFalse);
      expect(store.writes, 0);
      await first.unlockMaster(_password, protect: true);
      await source.db.close();
      await protection.open(first.master);
      protection.close();
      final marker = await File('${source.root.path}/library-key.v1')
          .readAsString();
      expect(marker, isNot(contains(_password)));
      for (final secret in (first.master.deviceKeys()['keys'] as Map).values) {
        expect(marker, isNot(contains(secret)));
      }

      protection = LibraryProtection(source.root, protection.database);
      await protection.load();
      final second = device(protection);
      await second.unlockMaster(_password);
      await protection.open(second.master);
      expect(await vaultFrame(second.master.call, 'other', oldFrame), [3, 5]);
      expect(
        await second.synchronize(endpoint: _account, appToken: 'cloud-token'),
        isTrue,
        reason: second.message,
      );
      expect(store.writes, 0);
    },
  );

  test(
    'local-only opt-in record needs no account and is removed on opt-out',
    () async {
      final session = device(protection);
      await session.unlockMaster(_password, save: true);
      expect(jsonDecode(store.data!)['kind'], 'library');
      expect(store.data, isNot(contains(_password)));
      final next = device(protection);
      await next.initialize();
      expect(next.hasMaster, isTrue);
      expect(next.unlocked, isFalse);
      expect(next.remember, isTrue);
      await next.setRemember(false);
      expect(store.data, isNot(contains('derived')));
      final restart = device(protection);
      await restart.initialize();
      expect(restart.hasMaster, isFalse);
      expect(restart.configured, isTrue);
      expect(restart.remember, isFalse);
      await expectLater(
        restart.unlockMaster('another-password'),
        throwsA(isA<VaultUnlockFailure>()),
      );
      expect(restart.hasMaster, isFalse);
      expect(calls, 0);
    },
  );

  test('encrypted DB, original and cover round trip via one master, old importer, ZIP and offline history', () async {
    final book = File('${source.books.path}/private_book.epub');
    final data = Uint8List.fromList(
      List.generate(2 * 1024 * 1024 + 57, (i) => i % 139),
    );
    await book.writeAsBytes(data);
    final cover = File('${source.covers.path}/picture.png');
    final image = <int>[137, 80, 78, 71, 13, 10, 26, 10, 0, 1];
    await cover.writeAsBytes(image);
    await source.db.update('tb_books', {'cover_path': 'cover/picture.png'});
    await source.db.close();
    final session = device(protection);
    await session.unlockMaster(_password, protect: true);
    await protection.open(session.master);
    final db = await openLibraryDatabase(
      protection.database.path,
      protection.databaseKey!,
      7,
      (_, _, _) async => fail('upgrade'),
    );
    addTearDown(db.close);
    final local = LocalBackup(db, protection.root);
    expect(
      (await local.prepareExport()).info.bytes,
      data.length + image.length,
    );
    expect(await book.length(), greaterThan(data.length));
    final encrypted = File('${tmp.path}/saved.anxbackup');
    final zip = File('${tmp.path}/saved.zip');
    for (final out in [encrypted, zip]) {
      expect(
        await (await local.prepareExport()).write(
          master: out == encrypted ? session.master : null,
          save: (file) async {
            expect(await encryptedBackup(file), out == encrypted);
            expect(file.parent.listSync().length, 1);
            await file.copy(out.path);
            return true;
          },
        ),
        isTrue,
      );
    }
    await protection.verify(session.master);
    final other = await library(tmp, 'another');
    for (final file in [encrypted, zip]) {
      expect(
        await other.restore(
          file,
          password: file == encrypted ? _password : null,
          choose: overwrite,
        ),
        RestoreMode.replace,
      );
      final row = (await other.db.query('tb_books')).single;
      expect(
        await File('${other.root.path}/${row['file_path']}').readAsBytes(),
        data,
      );
      expect(
        await File('${other.root.path}/${row['cover_path']}').readAsBytes(),
        image,
      );
    }
    final oldKey = TestStore();
    final history = LocalHistory(
      () async => local,
      oldKey,
      master: () => session.master.forLibrary(LibraryPurpose.history),
    );
    expect((await history.capture(3)).created, isTrue);
    expect(oldKey.writes, 0);
    final id = (await history.list()).single.id;
    await book.delete();
    await cover.delete();
    expect(await history.restore(id, overwrite), RestoreMode.replace);
    Future<void> verify() async {
      final row = (await db.query('tb_books')).single;
      final file = File('${local.root.path}/${row['file_path']}');
      expect(await file.length(), greaterThan(data.length));
      expect(await file.contentBytes(), data);
      final art = File('${local.root.path}/${row['cover_path']}');
      expect(await art.contentBytes(), image);
      expect(await art.length(), greaterThan(image.length));
      expect(
        local.root.listSync().where((e) => e.path.contains('.anx-transfer-')),
        isEmpty,
      );
    }

    await verify();
    expect(
      await local.restore(encrypted, master: session.master, choose: overwrite),
      RestoreMode.replace,
    );
    await verify();
    expect(await local.restore(zip, choose: merge), RestoreMode.merge);
    await verify();
    await protection.verify(session.master);
    expect(store.writes, 0);
  });

  test('interrupted cloud download resumes with ciphertext, range reads and explicit sharing expose just the requested bytes', () async {
    final session = device(protection);
    await source.db.close();
    await session.unlockMaster(_password, protect: true);
    await protection.open(session.master);
    final journal = await Directory('${source.root.path}/vault-v1/${'a' * 64}')
        .create(recursive: true);
    final transfer = BookTransfer(
      remote,
      journal,
      (name, data, {seal = false}) =>
          vaultFrame(session.master.call, name, data, seal: seal),
    );
    final data = Uint8List.fromList(
      List.generate(2 * frameSize + 127, (i) => i % 127),
    );
    final id = 'book/${sha256.convert(data)}';
    final object = BookObject(
      id,
      data.length,
      await transfer.stage(id, data.length, Stream.value(data)),
    );
    await transfer.publish(object);
    await transfer.discardUpload(object.id);
    remote.offsets.clear();
    remote.breakAfter = object.stride + 100;
    await expectLater(
      transfer.download(object),
      throwsA(isA<SocketException>()),
    );
    final partial = journal.listSync().whereType<File>().singleWhere(
      (e) => e.path.endsWith('.frames'),
    );
    expect(await partial.length(), object.stride);
    expect((await partial.readAsBytes()).take(64), isNot(data.take(64)));
    final target = File('${source.books.path}/read.pdf');
    await (await transfer.download(object)).moveContent(target);
    expect(remote.offsets, [0, object.stride]);
    expect(journal.listSync(), isEmpty);
    expect(await target.length(), greaterThan(data.length));
    expect(await target.contentBytes(), data);
    final url = Uri.parse('http://127.0.0.1/book/test.pdf');
    final head = await serveBookBytes(target, shelf.Request('HEAD', url));
    expect(head.contentLength, data.length);
    final result = await serveBookBytes(
      target,
      shelf.Request('GET', url, headers: {'Range': 'bytes=262141-262155'}),
    );
    expect(result.statusCode, 206);
    expect(result.headers['cache-control'], 'no-store');
    expect(
      await result.read().expand((e) => e).toList(),
      data.sublist(262141, 262156),
    );
    File? shared;
    await expectLater(
      withShareableFile(target, tmp, (file) async {
        shared = file;
        expect(await file.readAsBytes(), data);
        throw StateError('share interrupted');
      }),
      throwsStateError,
    );
    expect(await shared!.exists(), isFalse);
    expect(await target.contentBytes(), data);
  });

  test('import staging and generated chapters are sealed and cleaned on cancellation', () async {
    final session = device(protection);
    await source.db.close();
    await session.unlockMaster(_password, protect: true);
    await protection.open(session.master);
    final original = await File('${tmp.path}/readme.txt')
        .writeAsString('private chapter');
    Directory? work;
    await expectLater(
      ImportSession.withCopy(original, tmp, (file, dir) async {
        work = dir;
        expect(file.protectedContent, isTrue);
        expect(utf8.decode(await file.contentBytes()), 'private chapter');
        final epub = await createEpub('my title', 'example', [
          Section('name', 'private chapter', 1),
        ], workspace: dir);
        expect(epub.protectedContent, isTrue);
        expect((await readEpubMetadata(epub)).title, 'my title');
        expect(await epub.length(), greaterThan(await epub.contentLength()));
        expect(dir.listSync(), hasLength(2));
        throw StateError('cancel');
      }),
      throwsStateError,
    );
    expect(await work!.exists(), isFalse);
    expect(await original.readAsString(), 'private chapter');
  });

  test('authenticated legacy history is rebound once, then readable without the device secret', () async {
    final legacy = TestStore();
    final legacyKey = await VaultCipher.temporary();
    addTearDown(legacyKey.dispose);
    final history = LocalHistory(
      () async => source,
      legacy,
      master: legacyKey.copy,
    );
    await history.capture(5);
    final record = File('${source.root.path}/local-history-v1/library-key.v1');
    // Recreate the previous format with the snapshot key in the device store.
    await record.delete();
    legacy.data = base64.encode(legacyKey.copyForDevice());
    final before = legacy.data!;
    final session = device(protection);
    await session.unlockMaster(_password);
    final migrated = LocalHistory(
      () async => source,
      legacy,
      master: () => session.master.forLibrary(LibraryPurpose.history),
    );
    final old = (await migrated.list()).single;
    expect(legacy.data, isNull);
    expect(base64.encode(await record.readAsBytes()), isNot(contains(before)));
    await addBook(source, 'second');
    await migrated.capture(5);
    expect((await migrated.list()).length, 2);
    expect(await migrated.restore(old.id, overwrite), RestoreMode.replace);
    expect((await source.db.query('tb_books')).single['title'], 'private_book');
    expect(legacy.data, isNull);
  });
}
