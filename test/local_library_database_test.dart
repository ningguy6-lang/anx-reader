import 'dart:io';

import 'dart:typed_data';

import 'package:anx_reader/service/local_library/database.dart';
import 'package:anx_reader/service/vault/vault_cipher.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  test(
    'SQLCipher preserves the schema version, contents and next id both ways',
    () async {
      final root = await Directory.systemTemp.createTemp('library-db-');
      addTearDown(() => root.delete(recursive: true));
      final src = '${root.path}/start.db';
      final locked = '${root.path}/locked.db';
      final end = '${root.path}/end.db';
      final fixture = sqlite3.open(src);
      fixture.execute(
        "PRAGMA journal_mode=WAL; CREATE TABLE tb_books (id INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT); INSERT INTO tb_books VALUES(1, 'my title'),(8, 'old'); DELETE FROM tb_books WHERE id=8;",
      );
      fixture.execute(
        "CREATE TABLE tb_notes (book_id INTEGER, update_time TEXT, body TEXT);"
        "INSERT INTO tb_notes VALUES(1,'2026-01-01','first note');",
      );
      fixture.userVersion = 7;
      fixture.close();
      final cipher = await VaultCipher.create(
        Uint8List.fromList(List.generate(32, (i) => i + 1)),
      );
      addTearDown(cipher.dispose);
      await exportLibraryDatabase(src, locked, cipher.copyForDevice(), true);
      expect(
        String.fromCharCodes(await File(locked).readAsBytes()),
        isNot(contains('my title')),
      );
      expect(
        String.fromCharCodes(await File(locked).readAsBytes()),
        isNot(startsWith('SQLite format 3')),
      );
      final read = await openLibraryDatabase(
        locked,
        cipher,
        7,
        (_, _, _) async => fail('upgraded'),
      );
      expect(
        (await read.rawQuery('PRAGMA user_version')).single.values.single,
        7,
      );
      expect((await read.query('tb_books')).single['title'], 'my title');
      final plan = await read.rawQuery(
        'EXPLAIN QUERY PLAN SELECT * FROM tb_notes '
        'WHERE book_id=? ORDER BY update_time DESC',
        [1],
      );
      expect(plan.single['detail'], contains('anx_notes_book_time'));
      expect((await read.query('tb_notes')).single['body'], 'first note');
      expect(await read.insert('tb_books', {'title': 'book 2'}), 9);
      await read.close();
      await exportLibraryDatabase(locked, end, cipher.copyForDevice(), false);
      final restored = sqlite3.open(end);
      try {
        expect(restored.userVersion, 7);
        expect(
          restored.select('SELECT body FROM tb_notes').single['body'],
          'first note',
        );
        expect(
          restored
              .select('select title from tb_books order by id')
              .map((r) => r['title']),
          ['my title', 'book 2'],
        );
      } finally {
        restored.close();
      }
    },
  );
}
