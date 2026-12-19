import 'dart:io';

import 'package:anx_reader/dao/book_note.dart';
import 'package:anx_reader/dao/book.dart';
import 'package:anx_reader/models/book.dart';
import 'package:anx_reader/dao/database.dart';
import 'package:anx_reader/models/book_note.dart';
import 'package:anx_reader/service/vault/library.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _Books extends BookDao {
  final Database db;
  _Books(this.db);
  @override
  Future<Database> get database async => db;
}

class _Notes extends BookNoteDao {
  final Database db;
  _Notes(this.db);
  @override
  Future<Database> get database async => db;
}

void main() {
  late Database db;
  late _Notes dao;
  late Directory dir;
  BookNote select([String cfi = 'epubcfi(1)']) => BookNote(
    bookId: 1,
    content: 'excerpt',
    cfi: cfi,
    chapter: '1',
    type: 'highlight',
    color: 'yellow',
    updateTime: DateTime.now(),
  );
  setUp(() async {
    sqfliteFfiInit();
    dir = await Directory.systemTemp.createTemp('anx-notes-');
    db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    dao = _Notes(db);
    await db.execute(createBookSQL);
    await db.execute(createNoteSQL);
    await db.execute('ALTER TABLE tb_notes ADD COLUMN reader_note TEXT');
    await db.execute(createReadingTimeSQL);
    await db.insert('tb_books', {
      'title': 'A',
      'file_path': 'file/a.epub',
      'is_deleted': 0,
      'create_time': '2026-01-01',
      'update_time': '2026-01-01',
    });
    await File('${dir.path}/a.epub').writeAsString('synthetic');
  });
  tearDown(() async {
    await db.close();
    await dir.delete(recursive: true);
  });
  test('an older reading page cannot restore stale metadata or a newer remote position', () async {
    final progress = ReaderProgress(
      _Books(db),
      Book.fromDb((await db.query('tb_books')).single),
    );
    await db.update('tb_books', {
      'title': 'remote',
      'author': 'author',
      'cover_path': 'cover/remote',
    });
    await Future.wait([
      for (var i = 1; i <= 20; i++) progress.save('cfi$i', i / 20),
    ]);
    final row = (await db.query('tb_books')).single;
    expect(row['title'], 'remote');
    expect(row['author'], 'author');
    expect(row['cover_path'], 'cover/remote');
    expect(row['last_read_position'], 'cfi20');
    await db.update('tb_books', {'last_read_position': 'newer'});
    expect(await progress.save('stale', .1), false);
    expect(await progress.save('stale', .1), false);
    expect((await db.query('tb_books')).single['last_read_position'], 'newer');
    expect(await progress.save('next', .5), true);
  });
  test('reselection, cancellation, direct click and style edits keep vault identity', () async {
    final first = await dao.commit(select(), thought: 'private');
    final before = await readLibrary(db, dir);
    expect((await dao.resolve(select()))!.toMap(), first.toMap());
    expect((await dao.resolve(first))!.toMap(), first.toMap());
    expect(await dao.resolve(select('other')), isNull);
    expect(
      (await dao.commit(select(), onlyIfMissing: true)).toMap(),
      first.toMap(),
    );
    expect((await db.query('tb_notes')).single, first.toMap());
    final next = await dao.commit(select(), color: 'red');
    expect(next.readerNote, 'private');
    final latest = await dao.commit(next, type: 'underline', thought: 'new');
    expect(latest.color, 'red');
    expect(latest.type, 'underline');
    expect(latest.id, first.id);
    expect(latest.createTime, first.createTime);
    final after = await readLibrary(db, dir);
    expect(after.keys, before.keys);
    expect(
      after.entries
          .singleWhere((e) => e.key.startsWith('note/'))
          .value
          .value['reader_note'],
      'new',
    );
  });
  test(
    'independent concurrent writes merge, stale edits and deletes fail closed',
    () async {
      final note = await dao.commit(select(), thought: 'old');
      await Future.wait([
        dao.commit(note, color: 'blue'),
        dao.commit(note, thought: 'new'),
      ]);
      final actual = (await dao.resolve(note))!;
      expect(actual.readerNote, 'new');
      expect(actual.color, 'blue');
      await expectLater(dao.commit(note, thought: 'other'), throwsStateError);
      await db.delete('tb_notes');
      await expectLater(dao.commit(actual, color: 'red'), throwsStateError);
      expect(await db.query('tb_notes'), isEmpty);
    },
  );
  for (final trigger in ['IGNORE', "ABORT,'disk'"]) {
    test('failed update $trigger leaves stored fields intact', () async {
      final saved = await dao.commit(select(), thought: 'old');
      await db.execute(
        'CREATE TRIGGER disk BEFORE UPDATE ON tb_notes BEGIN SELECT RAISE($trigger); END',
      );
      await expectLater(
        dao.commit(saved, thought: 'new', type: 'underline'),
        throwsA(anything),
      );
      expect((await dao.resolve(saved))!.toMap(), saved.toMap());
    });
  }
  test(
    'same-range import and racing auto marks count only committed rows',
    () async {
      expect(await dao.importNew(1, [select(), select()]), 1);
      expect(await dao.importNew(1, [select()]), 0);
      final marks = await Future.wait([
        for (final color in ['blue', 'red'])
          dao.commit(select('b'), onlyIfMissing: true, color: color),
      ]);
      expect(marks.first.id, marks.last.id);
      expect(await db.query('tb_notes'), hasLength(2));
    },
  );
}
