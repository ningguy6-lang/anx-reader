import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:anx_reader/dao/database.dart';
import 'package:anx_reader/service/vault/library.dart';
import 'package:anx_reader/service/vault/transport.dart';
import 'package:anx_reader/service/vault/vault.dart';
import 'package:anx_reader/service/vault/vault_cipher.dart';

import 'vault_test.dart' show Memory;

import 'package:anx_reader/dao/reading_time_edits.dart';
import 'package:anx_reader/enums/chart_mode.dart';

void main() {
  test('a zero-row delete or storage error rolls back the whole selection and receipt across restart', () async {
    sqfliteFfiInit();
    final root = await Directory.systemTemp.createTemp('stat-test-');
    final path = '${root.path}/time.db';
    var db = await databaseFactoryFfi.openDatabase(path);
    addTearDown(() async {
      await db.close();
      await root.delete(recursive: true);
    });
    await db.execute(createBookSQL);
    await db.execute(createReadingTimeSQL);
    for (final id in [1, 2]) {
      await db.insert('tb_books', {
        'id': id,
        'title': 'T',
        'file_path': 'file/$id',
        'is_deleted': 0,
      });
      for (final day in ['2024-02-28', '2024-02-29', '2024-03-01']) {
        await db.insert('tb_reading_time', {
          'book_id': id,
          'date': day,
          'reading_time': 60,
        });
      }
    }
    final range = TimePeriod.forView(
      DateTime(2024, 2, 29),
      ChartMode.month,
      false,
    );
    final edit = await TimeEdit.preview(db, 1, 'file/1', range);
    expect(edit.seconds, 120);
    for (final failure in ['IGNORE', "ABORT, 'disk failure'"]) {
      await db.execute(
        "CREATE TRIGGER fail BEFORE DELETE ON tb_reading_time WHEN OLD.date='2024-02-29' BEGIN SELECT RAISE($failure); END",
      );
      await expectLater(edit.commit(db), throwsA(anything));
      expect((await db.query('tb_reading_time')).length, 6);
      expect(await ReadingTrash.list(db), isEmpty);
      expect(await ReadingTrash.pending(db), isEmpty);
      await db.execute('DROP TRIGGER fail');
    }
    final op = await edit.commit(db);
    await db.close();
    db = await databaseFactoryFfi.openDatabase(path);
    expect((await db.query('tb_reading_time')).length, 4);
    expect((await ReadingTrash.list(db)).single['op'], op);
    await db.insert('tb_reading_time', {
      'book_id': 1,
      'date': '2024-02-29',
      'reading_time': 30,
    });
    await ReadingTrash.undo(db, op);
    expect((await db.query('tb_reading_time')).length, 6);
    expect(
      (await db.rawQuery(
        "SELECT reading_time FROM tb_reading_time WHERE date='2024-02-29' AND book_id=1",
      )).single['reading_time'],
      90,
    );
    expect(await ReadingTrash.pending(db), isEmpty);
  });

  test(
    'existing secondary vault and newly added vault after time deletion',
    () async {
      sqfliteFfiInit();
      final root = await Directory.systemTemp.createTemp('anx-audit-delete-');
      final remote = Memory();
      final cipher = await VaultCipher.create(randomBytes(32));
      addTearDown(() async {
        cipher.dispose();
        await root.delete(recursive: true);
      });
      final ds = <String, Database>{};
      final dirs = <String, Directory>{};
      for (final name in ['a', 'b', 'c']) {
        final db = await databaseFactoryFfi.openDatabase(
          '${root.path}/$name.db',
        );
        ds[name] = db;
        dirs[name] = await Directory('${root.path}/$name-files').create();
        addTearDown(db.close);
        for (final sql in [
          createBookSQL,
          createNoteSQL,
          'ALTER TABLE tb_notes ADD COLUMN reader_note TEXT',
          createReadingTimeSQL,
        ]) {
          await db.execute(sql);
        }
      }
      Future<Result> sync(String name) async => Vault(
        remote,
        Directory('${root.path}/$name'),
        cipher.call,
      ).run(snapshot: await captureLibrary(ds[name]!, dirs[name]!));
      Future<int> countRows(String name) async =>
          (await ds[name]!.query('tb_reading_time')).length;
      final a = ds['a']!;
      await File('${dirs["a"]!.path}/sample.epub').writeAsString('book');
      await a.insert('tb_books', {
        'id': 12,
        'title': 'A',
        'file_path': 'file/sample.epub',
        'is_deleted': 0,
      });
      for (final d in ['2025-01-01', '2026-02-12', '2026-04-22']) {
        await a.insert('tb_reading_time', {
          'book_id': 12,
          'date': d,
          'reading_time': 60,
        });
      }
      final initial = await sync('a');
      expect((await sync('b')).digest, initial.digest);
      expect(await countRows('b'), 3);
      final period = TimePeriod.forView(
        DateTime(2026, 2, 12),
        ChartMode.week,
        true,
      );
      Future<TimeEdit> preview() =>
          TimeEdit.preview(a, 12, 'file/sample.epub', period);
      final edit = await preview();
      expect(edit.seconds, 60);
      final op = await edit.commit(a);
      await expectLater(edit.commit(a), throwsStateError);
      final removed = await sync('a');
      final b = await sync('b');
      final again = await sync('b');
      final c = await sync('c');
      final rows = await Future.wait(['a', 'b', 'c'].map(countRows));
      expect(rows, [2, 2, 2]);
      expect(b.conflicts, 0);
      expect([removed, b, again, c].map((v) => v.digest).toSet().length, 1);
      expect((await ReadingTrash.list(a)).single['op'], op);
      await ReadingTrash.undo(a, op);
      await expectLater(ReadingTrash.undo(a, op), throwsStateError);
      await sync('a');
      await sync('b');
      await sync('c');
      for (final db in ds.values) {
        expect((await db.query('tb_reading_time')).length, 3);
        expect(await ReadingTrash.list(db), isEmpty);
      }
      final stale = await preview();
      await a.rawUpdate(
        "UPDATE tb_reading_time SET reading_time=90 WHERE date='2026-02-12'",
      );
      await expectLater(stale.commit(a), throwsStateError);
      await sync('a');
      await sync('b');
      await sync('c');
      await (await preview()).commit(a);
      await a.update(ReadingTrash.table, {'expires': 0});
      expect(await ReadingTrash.list(a), isEmpty);
      await sync('a');
      await sync('c');
      expect(await countRows('c'), 2);
      await ds['b']!.rawUpdate(
        "UPDATE tb_reading_time SET reading_time=120 WHERE date='2026-02-12'",
      );
      expect((await sync('b')).conflicts, greaterThan(0));
      expect(await countRows('b'), 3);
      final week = TimePeriod.forView(
        DateTime(2026, 1, 1),
        ChartMode.week,
        false,
      );
      expect(week.args, ['2025-12-29', '2026-01-04']);
      expect(
        TimePeriod.forView(DateTime(2024, 2, 1), ChartMode.month, false).end,
        '2024-02-29',
      );
    },
  );
}
