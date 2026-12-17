import 'dart:convert';
import 'dart:io';

import 'package:anx_reader/dao/database.dart';
import 'package:anx_reader/service/vault/library.dart';
import 'package:anx_reader/service/vault/transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  test('projects committed allowlisted columns only and rejects escaped book paths', () async {
    sqfliteFfiInit();
    final dir = await Directory.systemTemp.createTemp('anx-library-');
    addTearDown(() => dir.delete(recursive: true));
    final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    addTearDown(db.close);
    await db.execute(createBookSQL);
    await db.execute(createNoteSQL);
    await db.execute('ALTER TABLE tb_notes ADD COLUMN reader_note TEXT');
    await db.execute(createReadingTimeSQL);
    await db.execute('CREATE TABLE preferences (key TEXT)');
    await db.insert('preferences', {'key': 'DO_NOT_UPLOAD'});
    await db.insert('tb_books', {
      'title': 'test',
      'file_path': 'file/local.epub',
      'description': 'DO_NOT_UPLOAD',
      'last_read_position': 'cfi',
      'is_deleted': 0,
    });
    await db.insert('tb_notes', {
      'book_id': 1,
      'content': 'x',
      'reader_note': 'y',
      'create_time': 't',
      'cfi': 'a',
    });
    await db.insert('tb_reading_time', {
      'book_id': 1,
      'date': '2026-01-01',
      'reading_time': 43,
    });
    await File('${dir.path}/local.epub').writeAsString('book');
    await File('${dir.path}/log.txt').writeAsString('DO_NOT_UPLOAD');
    final rows = await readLibrary(db, dir);
    expect(
      rows.keys.map((k) => k.split('/').first),
      unorderedEquals(['book', 'progress', 'note', 'report']),
    );
    final json = jsonEncode(rows.values.map((r) => r.value).toList());
    expect(json, isNot(contains('DO_NOT_UPLOAD')));
    expect(json, isNot(contains('local.epub')));
    expect((await db.query('preferences')).single['key'], 'DO_NOT_UPLOAD');
    await db.update('tb_books', {'file_path': 'file/../log.txt'});
    await expectLater(readLibrary(db, dir), throwsA(isA<VaultFailure>()));
  });
}
