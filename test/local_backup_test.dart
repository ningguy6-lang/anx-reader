import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:anx_reader/dao/database.dart';
import 'package:anx_reader/service/backup/backup_archive.dart';
import 'package:anx_reader/service/backup/local_backup.dart';
import 'package:anx_reader/service/local_library/protection.dart';
import 'package:anx_reader/service/vault/key.dart';
import 'package:anx_reader/service/vault/library.dart';
import 'package:anx_reader/service/vault/transport.dart';
import 'package:anx_reader/widgets/settings/local_backup.dart';
import 'package:archive/archive_io.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const pass = 'local-backup-123';
const now = '2026-01-05T12:00:00.000';
const info = (books: 2, folders: 1, notes: 3, bytes: 1024, skipped: 1);
Future<RestoreMode?> merge(RestorePreview p) async => RestoreMode.merge;
Future<RestoreMode?> overwrite(RestorePreview p) async => RestoreMode.replace;

Future<LocalBackup> library(Directory tmp, String name) async {
  final root = await Directory('${tmp.path}/$name').create();
  final db = await databaseFactoryFfi.openDatabase('${root.path}/db');
  addTearDown(db.close);
  for (final sql in [
    createBookSQL,
    createGroupSQL,
    createNoteSQL,
    createReadingTimeSQL,
    createStyleSQL,
    'ALTER TABLE tb_books ADD COLUMN group_id INTEGER',
    'ALTER TABLE tb_books ADD COLUMN rating REAL',
    'ALTER TABLE tb_books ADD COLUMN file_md5 TEXT',
    'ALTER TABLE tb_notes ADD COLUMN reader_note TEXT',
  ]) {
    await db.execute(sql);
  }
  await db.insert('tb_groups', {'id': 0, 'name': 'root'});
  final service = LocalBackup(db, root);
  await service.books.create();
  await service.covers.create();
  return service;
}

Future<int> addBook(
  LocalBackup service,
  String title, {
  bool missing = false,
  int folder = 0,
}) async {
  final path = 'file/$title.epub';
  if (!missing) await bookFile(service.books, path).writeAsString(title);
  return service.db.insert('tb_books', {
    'file_path': path,
    'title': title,
    'author': 'writer',
    'group_id': folder,
    'last_read_position': 'pos',
    'reading_percentage': .2,
    'create_time': now,
    'update_time': now,
    'is_deleted': 0,
  });
}

Future<File> exportData(
  LocalBackup src,
  Directory tmp, {
  String? password,
}) async {
  final out = File('${tmp.path}/backup');
  final key = password == null ? null : PasswordCipher(password);
  if (key != null) {
    addTearDown(key.dispose);
    final library = LibraryProtection(src.root, File(src.db.path));
    await library.load();
    await library.bind(key);
    key.forgetPassword();
  }
  expect(
    await (await src.prepareExport()).write(
      master: key,
      save: (file) async {
        await file.copy(out.path);
        return true;
      },
    ),
    true,
  );
  return out;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  group('offline library', () {
    late Directory tmp;
    late LocalBackup a, b;
    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('local-test');
      addTearDown(() => tmp.delete(recursive: true));
      a = await library(tmp, 'a');
      b = await library(tmp, 'b');
      await a.db.insert('tb_groups', {
        'id': 6,
        'parent_id': 0,
        'name': 'parent',
      });
      await a.db.insert('tb_groups', {
        'id': 4,
        'parent_id': 6,
        'name': 'child',
      });
      final id = await addBook(a, 'alpha', folder: 4);
      await File('${a.covers.path}/art.png')
          .writeAsBytes([137, 80, 78, 71, 13, 10, 26, 10, 0]);
      await a.db.update('tb_books', {'cover_path': 'cover/art.png'});
      await a.db.insert('tb_notes', {
        'book_id': id,
        'content': 'note',
        'reader_note': 'private',
        'cfi': 'p',
        'type': 'highlight',
        'create_time': now,
        'update_time': now,
      });
      await a.db.insert('tb_reading_time', {
        'book_id': id,
        'reading_time': 75,
        'date': '2026-01-05',
      });
      await a.db.insert('tb_styles', {
        'font_size': 1.0,
        'font_family': 'tag',
        'line_height': 137,
      });
      await a.db.insert('tb_styles', {
        'font_size': 2.0,
        'line_height': id,
        'letter_spacing': 1,
      });
      await a.db.execute('CREATE TABLE private_data(secret TEXT)');
      await a.db.insert('private_data', {'secret': 'never-in-the-zip'});
      await File('${a.root.path}/anx_shared_prefs.json')
          .writeAsString('never-in-the-zip');
    });

    test('plain ZIP, remap folders, tags and reading rows, merge twice and replace', () async {
      await addBook(a, 'cloud', missing: true);
      final backup = await exportData(a, tmp);
      expect(await encryptedBackup(backup), false);
      expect(
        latin1.decode(await backup.readAsBytes()),
        isNot(contains('never-in-the-zip')),
      );
      final id = await addBook(b, 'other');
      await b.restore(
        backup,
        choose: (p) async {
          expect(p.backup.skipped, 1);
          expect(p.backup.books, 1);
          expect(p.currentBooks, 1);
          return RestoreMode.merge;
        },
      );
      final db = b.db;
      final row = (await db.query(
        'tb_books',
        where: 'id!=?',
        whereArgs: [id],
      )).single;
      expect(
        row['group_id'],
        (await db.query('tb_groups', where: "name='child'")).single['id'],
      );
      expect(
        (await db.query(
          'tb_styles',
          where: 'font_size=2',
        )).single['line_height'],
        row['id'],
      );
      expect((await db.query('tb_notes')).single['book_id'], row['id']);
      expect(await File('${b.root.path}/${row['cover_path']}').exists(), true);
      await db.update(
        'tb_books',
        {'title': 'local'},
        where: 'id=?',
        whereArgs: [row['id']],
      );
      await db.update('tb_notes', {'reader_note': 'local'});
      await db.update('tb_reading_time', {'reading_time': 90});
      await b.restore(backup, choose: merge);
      expect(await db.query('tb_books'), hasLength(2));
      expect((await db.query('tb_notes')).single['reader_note'], 'local');
      expect((await db.query('tb_reading_time')).single['reading_time'], 90);
      expect(await db.query('tb_styles'), hasLength(2));
      expect(await db.query('tb_groups'), hasLength(3));
      await b.restore(backup, choose: overwrite);
      expect((await db.query('tb_books')).single['title'], 'alpha');
      expect((await db.query('tb_notes')).single['reader_note'], 'private');
      expect((await db.query('tb_reading_time')).single['reading_time'], 75);
      expect(await b.books.list().toList(), hasLength(1));
      expect((await captureLibrary(db, b.books)).localRestore, isNotNull);
    });
    test('encrypted multi-frame round trip rejects altered, truncated and wrong-password data before confirmation', () async {
      await File('${a.books.path}/alpha.epub').writeAsBytes(Uint8List(1200000));
      final backup = await exportData(a, tmp, password: pass);
      expect(await encryptedBackup(backup), true);
      final bytes = await backup.readAsBytes();
      expect(latin1.decode(bytes), isNot(contains('private')));
      var previews = 0;
      Future<RestoreMode> choose(RestorePreview p) async {
        previews++;
        return RestoreMode.replace;
      }

      await expectLater(
        b.restore(backup, password: 'wrong-password-123', choose: choose),
        throwsA(isA<VaultUnlockFailure>()),
      );
      await backup.writeAsBytes(bytes.sublist(0, bytes.length - 1));
      await expectLater(
        b.restore(backup, password: pass, choose: choose),
        throwsA(isA<VaultFailure>()),
      );
      bytes.last ^= 1;
      await backup.writeAsBytes(bytes);
      await expectLater(
        b.restore(backup, password: pass, choose: choose),
        throwsA(isA<VaultFailure>()),
      );
      expect(previews, 0);
      bytes.last ^= 1;
      await backup.writeAsBytes(bytes);
      await b.restore(backup, password: pass, choose: choose);
      expect(previews, 1);
      expect((await b.books.list().first).statSync().size, 1200000);
      expect(
        await b.root
            .list()
            .where((f) => f.path.contains('.anx-transfer-'))
            .toList(),
        isEmpty,
      );
    });
    test('cancel, changed data, malformed archive and SQLite rollback keep old files intact', () async {
      final backup = await exportData(a, tmp);
      await addBook(b, 'safe');
      await b.restore(backup, choose: (_) async => null);
      await expectLater(
        b.restore(
          backup,
          choose: (_) async {
            await b.db.update('tb_books', {'title': 'edited'});
            return RestoreMode.replace;
          },
        ),
        throwsA(isA<VaultRetry>()),
      );
      await b.db.execute(
        "CREATE TRIGGER fail BEFORE INSERT ON tb_notes BEGIN SELECT RAISE(ABORT,'failure'); END",
      );
      await expectLater(
        b.restore(backup, choose: overwrite),
        throwsA(anything),
      );
      final bad = File('${tmp.path}/bad.zip');
      final zip = ZipFileEncoder()..create(bad.path);
      zip.addArchiveFile(ArchiveFile.bytes('library.json', utf8.encode('{}')));
      await zip.close();
      await expectLater(b.restore(bad, choose: overwrite), throwsA(anything));
      expect((await b.db.query('tb_books')).single['title'], 'edited');
      expect(
        await (await b.books.list().single as File).readAsString(),
        'safe',
      );
      expect(await b.covers.list().toList(), isEmpty);
    });
    test(
      'legacy ZIP imports only known rows and referenced originals',
      () async {
        final backup = File('${tmp.path}/old.zip');
        final zip = ZipFileEncoder()..create(backup.path);
        await zip.addFile(File(a.db.path), legacyDatabase);
        await zip.addFile(
          File('${a.books.path}/alpha.epub'),
          'file/alpha.epub',
        );
        await zip.addFile(
          File('${a.root.path}/anx_shared_prefs.json'),
          'anx_shared_prefs.json',
        );
        await zip.close();
        await b.restore(
          backup,
          choose: (p) async {
            expect(p.legacy, true);
            return RestoreMode.merge;
          },
        );
        expect((await b.db.query('tb_notes')).single['content'], 'note');
        expect(
          await File('${b.root.path}/anx_shared_prefs.json').exists(),
          false,
        );
      },
    );
  });

  testWidgets(
    'export encryption is optional, overwrite requires separate confirmation',
    (tester) async {
      RestoreMode? result;
      bool? encrypted;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => Column(
                children: [
                  TextButton(
                    onPressed: () async {
                      encrypted = await showDialog<bool>(
                        context: ctx,
                        builder: (_) => const BackupExportDialog(info: info),
                      );
                    },
                    child: const Text('export'),
                  ),
                  TextButton(
                    onPressed: () async {
                      result = await chooseRestoreMode(ctx, (
                        backup: info,
                        currentBooks: 1,
                        legacy: false,
                      ));
                    },
                    child: const Text('import'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      Future<void> tap(String label) async {
        await tester.ensureVisible(find.text(label));
        await tester.pumpAndSettle();
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
      }

      await tap('export');
      expect(find.byType(TextFormField), findsNothing);
      expect(find.textContaining('使用书库主密码'), findsOneWidget);
      await tap('加密导出');
      expect(encrypted, isTrue);
      await tap('export');
      await tap('加密备份');
      expect(find.byType(TextFormField), findsNothing);
      await tap('导出普通 ZIP');
      expect(encrypted, isFalse);
      await tap('import');
      await tap('覆盖导入');
      await tap('取消');
      expect(result, isNull);
      await tap('import');
      await tap('覆盖导入');
      await tap('确认覆盖');
      expect(result, RestoreMode.replace);
      await tap('import');
      await tap('合并导入');
      expect(result, RestoreMode.merge);
    },
  );
}
