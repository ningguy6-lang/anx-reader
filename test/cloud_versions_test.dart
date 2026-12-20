import 'dart:convert';
import 'dart:io';

import 'package:anx_reader/service/backup/local_backup.dart';
import 'package:anx_reader/service/vault/library.dart';
import 'package:anx_reader/service/vault/transport.dart';
import 'package:anx_reader/service/vault/vault.dart';
import 'package:anx_reader/service/vault/vault_cipher.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'local_backup_test.dart'
    show library, addBook, now, exportData, overwrite;
import 'vault_test.dart' show Memory;

Future<Set<String>> all(List<MissingBook> items) async =>
    items.map((e) => e.hash).toSet();
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  late Directory tmp;
  late Memory cloud;
  late DateTime time;
  late VaultCipher cipher;
  late LocalBackup a, b;
  late Vault x, y;
  Future<LibrarySnapshot> capture(LocalBackup source) =>
      captureLibrary(source.db, source.books);
  Future<Result> sync(Vault vault, LocalBackup source) async =>
      vault.run(snapshot: await capture(source));
  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('versions');
    addTearDown(() => tmp.delete(recursive: true));
    cloud = Memory();
    time = DateTime.utc(2026, 1, 5, 12);
    cipher = await VaultCipher.create(randomBytes(32));
    addTearDown(cipher.dispose);
    a = await library(tmp, 'a');
    b = await library(tmp, 'b');
    x = Vault(
      cloud,
      Directory('${tmp.path}/x'),
      cipher.call,
      clock: () => time,
    );
    y = Vault(
      cloud,
      Directory('${tmp.path}/y'),
      cipher.call,
      clock: () => time,
    );
    final id = await addBook(a, 'alpha');
    await a.db.insert('tb_notes', {
      'book_id': id,
      'cfi': 'p',
      'content': 'alpha note',
      'type': 'highlight',
      'create_time': now,
      'update_time': now,
    });
  });
  test('custom reading history interval coalesces progress only, separately from uploads', () async {
    await sync(x, a);
    Future<void> update(int i, int interval) async {
      time = time.add(const Duration(minutes: 1));
      await a.db.update('tb_books', {'reading_percentage': i / 10});
      await x.run(
        snapshot: await capture(a),
        readingInterval: Duration(minutes: interval),
      );
    }

    await update(3, 5);
    await update(4, 5);
    expect((await y.history()).versions, hasLength(2));
    await sync(y, b);
    expect((await b.db.query('tb_books')).single['reading_percentage'], .4);
    time = time.add(const Duration(minutes: 3));
    await update(5, 5);
    expect((await y.history()).versions, hasLength(3));
    await update(6, 0);
    expect((await y.history()).versions, hasLength(4));
    await a.db.delete('tb_notes');
    await sync(x, a);
    expect((await y.history()).versions[1].reason, RestoreReason.deletion);
  });
  for (final cas in [true, false]) {
    test(
      'same-time commits retain newest journal cuts first (CAS $cas)',
      () async {
        cloud.cas = cas;
        await sync(x, a);
        await x.run(retention: (mode: RetentionMode.count, value: 5));
        for (var i = 0; i < 7; i++) {
          await a.db.update('tb_books', {'title': 'revision $i'});
          await sync(x, a);
        }
        await a.db.delete('tb_notes');
        await sync(x, a);
        final versions = (await y.history()).versions;
        expect(versions.length, 6);
        expect(versions[1].reason, RestoreReason.deletion);
        for (var i = 1; i < versions.length; i++) {
          expect(versions[i].at, versions.first.at);
          expect(
            versions[i].cut.values.single,
            versions.first.cut.values.single - i,
          );
        }
      },
    );
    test(
      'count retention shared between devices, no-op, reading coalesced, deletion preserved (CAS $cas)',
      () async {
        cloud.cas = cas;
        await sync(x, a);
        final keys = cloud.files.length;
        final first = (await y.history()).versions.single;
        expect(first.reason, RestoreReason.current);
        await sync(x, a);
        expect(cloud.files.length, keys);
        for (var i = 1; i <= 4; i++) {
          time = time.add(const Duration(minutes: 1));
          await a.db.update('tb_books', {'reading_percentage': i / 10});
          await sync(x, a);
        }
        expect((await y.history()).versions.map((v) => v.reason), [
          RestoreReason.current,
          RestoreReason.reading,
        ]);
        await a.db.delete('tb_notes');
        await sync(x, a);
        final before = (await y.history()).versions;
        expect(before[1].reason, RestoreReason.deletion);
        expect(before[1].notes, 1);
        await x.run(retention: (mode: RetentionMode.count, value: 5));
        expect((await y.history()).versions, hasLength(3));
        for (var i = 0; i < 7; i++) {
          time = time.add(const Duration(minutes: 1));
          await a.db.update('tb_books', {'title': 'edition $i'});
          await sync(x, a);
        }
        final history = await y.history();
        expect(history.retention, (mode: RetentionMode.count, value: 5));
        expect(history.versions, hasLength(6));
        expect(history.versions.map((v) => v.id).toSet(), hasLength(6));
        expect(cloud.bookWrites, 1);
        expect(
          cloud.files.values.any(
            (v) => latin1.decode(v.bytes).contains('alpha note'),
          ),
          false,
        );
        await y.run(retention: (mode: RetentionMode.days, value: 7));
        time = time.add(const Duration(days: 8));
        expect(
          (await x.history()).versions.single.reason,
          RestoreReason.current,
        );
      },
    );
  }
  test('restore a deleted book after restart on another device, authenticate bytes and attach tombstone parents', () async {
    await sync(x, a);
    await a.db.update('tb_books', {'is_deleted': 1});
    await sync(x, a);
    await sync(y, b);
    final point = (await y.history()).versions.single;
    expect(point.reason, RestoreReason.deletion);
    expect(await y.recover(point.id, await capture(b), (_) async => null), -1);
    expect(await b.db.query('tb_books'), isEmpty);
    final name = cloud.files.keys.firstWhere((s) => s != 'head');
    final old = cloud.files.remove(name)!;
    await expectLater(
      y.recover(point.id, await capture(b), all),
      throwsA(isA<VaultFailure>()),
    );
    expect(await b.db.query('tb_books'), isEmpty);
    cloud.files[name] = old;
    final head = cloud.files['head'];
    expect(
      await y.recover(point.id, await capture(b), (p) async {
        expect(p.single.title, 'alpha');
        expect(p.single.notes, 1);
        return all(p);
      }),
      greaterThan(0),
    );
    expect(cloud.files['head'], head);
    final row = (await b.db.query('tb_books')).single;
    expect(
      await bookFile(b.books, row['file_path'] as String).readAsString(),
      'alpha',
    );
    expect((await b.db.query('tb_notes')).single['content'], 'alpha note');
    expect((await sync(y, b)).conflicts, 0);
    expect(cloud.bookWrites, 1);
    expect((await x.history()).versions.first.books, 1);
    expect((await x.history()).versions.first.notes, 1);
  });
  test('selective recovery on a branch restores only the selected book and its own records', () async {
    cloud.cas = false;
    await addBook(a, 'beta');
    await sync(x, a);
    await a.db.update('tb_books', {'is_deleted': 1});
    await sync(x, a);
    await sync(y, b);
    final point = (await y.history()).versions.single;
    await y.recover(point.id, await capture(b), (items) async {
      expect(items.map((e) => e.title), unorderedEquals(['alpha', 'beta']));
      return {items.singleWhere((e) => e.title == 'alpha').hash};
    });
    expect((await b.db.query('tb_books')).single['title'], 'alpha');
    expect((await b.db.query('tb_notes')).single['content'], 'alpha note');
    expect((await sync(y, b)).conflicts, 0);
    expect(cloud.bookWrites, 2);
    expect((await x.history()).versions.first.books, 1);
  });
  test('note-only recovery keeps new metadata, needs no original and retries on races', () async {
    await sync(x, a);
    await a.db.delete('tb_notes');
    await a.db.update('tb_books', {'title': 'new title'});
    await sync(x, a);
    final point = (await x.history()).versions.last;
    await expectLater(
      x.recover(point.id, await capture(a), (p) async {
        await a.db.update('tb_books', {'reading_percentage': .7});
        return all(p);
      }),
      throwsA(isA<VaultRetry>()),
    );
    expect(await a.db.query('tb_notes'), isEmpty);
    final reads = cloud.offsets.length;
    expect(await x.recover(point.id, await capture(a), all), 1);
    expect((await a.db.query('tb_books')).single['title'], 'new title');
    expect((await a.db.query('tb_books')).single['reading_percentage'], .7);
    expect(cloud.offsets.length, reads);
    expect(await x.recover(point.id, await capture(a), all), 0);
  });
  test(
    'offline replacement does not delete unsupplied cloud records on next sync',
    () async {
      await sync(x, a);
      await addBook(b, 'other');
      final local = await exportData(b, tmp);
      final head = cloud.files['head'];
      await a.restore(local, choose: overwrite);
      expect(cloud.files['head'], head);
      expect(await a.db.query('tb_books'), hasLength(1));
      expect((await sync(x, a)).conflicts, 0);
      expect((await x.history()).versions.first.books, 2);
      expect((await x.history()).versions.first.notes, 1);
      expect(await a.db.query('tb_books'), hasLength(2));
    },
  );
}
