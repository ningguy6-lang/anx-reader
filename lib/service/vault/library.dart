import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../book_cover.dart';
import 'transport.dart';

typedef Json = Map<String, dynamic>;
typedef Library = Map<String, ({Json value, File? file})>;

const _formats = {
  '.epub',
  '.pdf',
  '.txt',
  '.mobi',
  '.azw',
  '.azw3',
  '.fb2',
  '.cbz',
};
const _noteFields = [
  'content',
  'cfi',
  'chapter',
  'type',
  'color',
  'create_time',
  'reader_note',
];
typedef _Rows = (List<Json>, List<Json>, List<Json>);

Future<_Rows> _rows(DatabaseExecutor tx) async => (
  await tx.query(
    'tb_books',
    orderBy: 'id',
    columns: [
      'id',
      'title',
      'author',
      'file_path',
      'cover_path',
      'is_deleted',
      'last_read_position',
      'reading_percentage',
    ],
  ),
  await tx.query(
    'tb_notes',
    orderBy: 'id',
    columns: [
      'id',
      'book_id',
      'content',
      'cfi',
      'chapter',
      'type',
      'color',
      'create_time',
      'reader_note',
    ],
  ),
  await tx.query(
    'tb_reading_time',
    orderBy: 'id',
    columns: ['id', 'book_id', 'date', 'reading_time'],
  ),
);
String _stamp(_Rows rows) => sha256
    .convert(utf8.encode(jsonEncode([rows.$1, rows.$2, rows.$3])))
    .toString();

Future<Library> readLibrary(Database db, Directory books) async =>
    (await captureLibrary(db, books)).project({});

Future<LibrarySnapshot> captureLibrary(
  Database db,
  Directory books, {
  Directory? covers,
}) async => LibrarySnapshot._(
  db,
  books,
  covers ?? Directory(p.join(books.parent.path, 'cover')),
  await db.transaction(_rows),
);

// Never accept a remote filename or SQLite ID. The encrypted local journal
// binds the application's own relative paths to confirmed content hashes.
File bookFile(Directory books, String path) {
  final name = p.posix.basename(path);
  check(
    path == 'file/$name' &&
        p.basename(name) == name &&
        !name.contains('\\') &&
        _formats.contains(p.extension(name).toLowerCase()),
    '书库包含不支持的路径或格式',
  );
  return File(p.join(books.path, name));
}

String fileStamp(FileStat stat) =>
    '${stat.size}/${stat.modified.microsecondsSinceEpoch}/${stat.changed.microsecondsSinceEpoch}';

class LibrarySnapshot {
  LibrarySnapshot._(this.db, this.books, this.covers, this._snapshot);
  final Database db;
  final Directory books, covers;
  final _Rows _snapshot;
  final _ids = <String, int>{};
  final paths = <String, dynamic>{};
  late Library library;

  Future<Library> project(Json previous) async {
    final rows = _snapshot;
    _ids.clear();
    paths.clear();
    final result = <String, ({Json value, File? file})>{};
    final ids = <Object?, String>{};
    final deleted = <Object?>{};
    void add(String key, Json data, [File? file]) {
      check(!result.containsKey(key), '记录标识重复，请先检查本地书库');
      result[key] = (value: data, file: file);
    }

    for (final row in rows.$1) {
      if (row['is_deleted'] == 1) {
        deleted.add(row['id']);
        continue;
      }
      final path = row['file_path'] as String;
      final file = bookFile(books, path);
      final name = p.posix.basename(path);
      final type = await FileSystemEntity.type(file.path, followLinks: false);
      final old = previous[path] as Json?;
      final String hash;
      final int size;
      if (type == FileSystemEntityType.notFound) {
        // Cloud-only rows still own their progress, notes and reading records.
        check(old != null, '缺少未同步的原书，请恢复文件后重试');
        hash = old!['hash'];
        size = old['size'];
        paths[path] = {'hash': hash, 'size': size};
      } else {
        check(
          type == FileSystemEntityType.file &&
              p.isWithin(
                await books.resolveSymbolicLinks(),
                await file.resolveSymbolicLinks(),
              ),
          '书库包含无效的文件路径',
        );
        final stat = await file.stat();
        final stamp = fileStamp(stat);
        size = stat.size;
        hash = old?['stamp'] == stamp
            ? old!['hash'] as String
            : (await sha256.bind(file.openRead()).first).toString();
        check(fileStamp(await file.stat()) == stamp, '原书正在修改，请稍后再同步');
        paths[path] = {'hash': hash, 'size': size, 'stamp': stamp};
      }
      ids[row['id']] = hash;
      _ids['book/$hash'] = row['id'] as int;
      add('book/$hash', {
        'title': row['title'],
        'author': row['author'],
        'format': p.extension(name),
        'size': size,
      }, type == FileSystemEntityType.file ? file : null);
      final coverPath = row['cover_path'] as String?;
      final cover = await localCover(covers, coverPath);
      if (cover != null) {
        final stat = await cover.stat();
        final stamp = fileStamp(stat);
        final cached = old?['cover'] as Json?;
        final unchanged =
            cached?['path'] == coverPath && cached?['stamp'] == stamp;
        final format = unchanged
            ? cached!['format'] as String
            : await coverFormat(cover);
        if (stat.size > 0 && format != null) {
          final digest = unchanged
              ? cached!['sha256'] as String
              : (await sha256.bind(cover.openRead()).first).toString();
          check(fileStamp(await cover.stat()) == stamp, '封面正在修改，请稍后再同步');
          paths[path]['cover'] = {
            'path': coverPath,
            'stamp': stamp,
            'sha256': digest,
            'format': format,
          };
          add('cover/$hash', {
            'sha256': digest,
            'format': format,
            'size': stat.size,
          }, cover);
        }
      }
      add('progress/$hash', {
        'position': row['last_read_position'],
        'percentage': row['reading_percentage'],
      });
    }
    for (final row in rows.$2) {
      if (deleted.contains(row['book_id'])) continue;
      final hash = ids[row['book_id']];
      check(hash != null);
      final key = 'note/$hash/${row['create_time']}/${row['cfi']}';
      _ids[key] = row['id'] as int;
      add(key, {for (final field in _noteFields) field: row[field]});
    }
    for (final row in rows.$3) {
      if (deleted.contains(row['book_id'])) continue;
      final hash = ids[row['book_id']];
      check(hash != null);
      final key = 'report/$hash/${row['date']}';
      _ids[key] = row['id'] as int;
      add(key, {'date': row['date'], 'seconds': row['reading_time']});
    }
    return library = result;
  }

  // Only apply authenticated, unambiguous records. Insert a normal bookshelf
  // row without creating a zero-byte placeholder the reader might try to open.
  Future<void> apply(
    Map<String, Json> changes,
    Map<String, File> receivedCovers,
    Future<void> Function() persistPaths,
  ) async {
    if (changes.isEmpty) return;
    final created = <String, String>{};
    final now = DateTime.now().toIso8601String();
    for (final entry in changes.entries) {
      final key = entry.key;
      if (!key.startsWith('book/') || _ids.containsKey(key)) continue;
      final value = entry.value['value'];
      final format = value['format'] as String;
      check(_formats.contains(format.toLowerCase()), '不支持的原书格式');
      final name = 'vault-${token()}$format';
      created[key] = name;
      paths['file/$name'] = {'hash': key.substring(5), 'size': value['size']};
    }
    // Make the association durable before committing the SQLite rows.
    if (created.isNotEmpty) await persistPaths();
    final installed = <String, File>{};
    final replaced = <String?>{};
    try {
      for (final entry in receivedCovers.entries) {
        final format = changes[entry.key]!['value']['format'] as String;
        final file = await newCoverFile(covers, format);
        installed[entry.key] = await entry.value.rename(file.path);
      }
      await db.transaction((tx) async {
        check(
          _stamp(await _rows(tx)) == _stamp(_snapshot),
          '本地书库在同步期间有变化，请再同步一次',
        );
        for (final entry in changes.entries.where(
          (e) => e.key.startsWith('book/'),
        )) {
          final key = entry.key;
          final value = entry.value['value'] as Json;
          final fields = <String, Object?>{
            'title': value['title'] as String?,
            'author': value['author'] as String?,
            'update_time': now,
          };
          if (_ids.containsKey(key)) {
            await tx.update(
              'tb_books',
              fields,
              where: 'id = ?',
              whereArgs: [_ids[key]],
            );
          } else {
            final name = created[key]!;
            _ids[key] = await tx.insert('tb_books', {
              ...fields,
              'file_path': 'file/$name',
              'cover_path': 'cover/$name.png',
              'is_deleted': 0,
              'create_time': now,
            });
          }
        }
        for (final entry in changes.entries) {
          final key = entry.key;
          final parts = key.split('/');
          if (parts.first == 'book') continue;
          final id = _ids['book/${parts[1]}'];
          check(id != null, '记录缺少对应的原书，已停止写入');
          final v = entry.value['value'] as Json;
          if (parts.first == 'cover') {
            final file = installed[key]!;
            final previous = await tx.query(
              'tb_books',
              columns: ['cover_path'],
              where: 'id = ?',
              whereArgs: [id],
            );
            replaced.add(previous.single['cover_path'] as String?);
            await tx.update(
              'tb_books',
              {'cover_path': 'cover/${p.basename(file.path)}'},
              where: 'id = ?',
              whereArgs: [id],
            );
            continue;
          }
          if (parts.first == 'progress') {
            check(key == 'progress/${parts[1]}');
            await tx.update(
              'tb_books',
              {
                'last_read_position': v['position'] as String?,
                'reading_percentage': v['percentage'] as num?,
                'update_time': now,
              },
              where: 'id = ?',
              whereArgs: [id],
            );
            continue;
          }
          final note = parts.first == 'note';
          check(
            note
                ? key == "note/${parts[1]}/${v['create_time']}/${v['cfi']}"
                : key == "report/${parts[1]}/${v['date']}",
          );
          final table = note ? 'tb_notes' : 'tb_reading_time';
          final fields = <String, Object?>{
            'book_id': id,
            if (note) ...{
              for (final field in _noteFields) field: v[field] as String?,
              'update_time': now,
            } else ...{
              'date': v['date'] as String,
              'reading_time': v['seconds'] as int,
            },
          };
          if (_ids.containsKey(key)) {
            await tx.update(
              table,
              fields,
              where: 'id = ?',
              whereArgs: [_ids[key]],
            );
          } else {
            await tx.insert(table, fields);
          }
        }
      });
    } catch (_) {
      // A concurrent edit or SQLite failure must leave the old files intact.
      for (final file in installed.values) {
        if (await file.exists()) await file.delete();
      }
      rethrow;
    }
    for (final path in replaced) {
      await removeUnusedCover(db, covers, path);
    }
  }
}
