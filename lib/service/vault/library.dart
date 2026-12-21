import 'package:anx_reader/service/local_library/files.dart';

import '../../dao/reading_time_edits.dart';

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../book_cover.dart';
import '../reading/evidence_report.dart';
import 'transport.dart';

typedef Json = Map<String, dynamic>;
typedef Library = Map<String, ({Json value, File? file})>;

const bookFormats = {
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
typedef _Rows = (
  List<Json>,
  List<Json>,
  List<Json>,
  List<Json>,
  String?,
  List<TimeRow>,
);

// This local-only marker is committed with an offline replacement. Each
// linked vault sees it once, even across restarts or account switches.
Future<void> markLocalRestore(DatabaseExecutor tx) async {
  await ReadingTrash.clear(tx);
  await tx.execute(
    'CREATE TABLE IF NOT EXISTS local_restore (id INTEGER PRIMARY KEY, generation TEXT NOT NULL)',
  );
  await tx.rawInsert('INSERT OR REPLACE INTO local_restore VALUES(1, ?)', [
    token(),
  ]);
}

Future<String?> _generation(DatabaseExecutor tx) async {
  final table = await tx.rawQuery(
    "SELECT 1 FROM sqlite_master WHERE type='table' AND name='local_restore'",
  );
  if (table.isEmpty) return null;
  return (await tx.query('local_restore', where: 'id=1')).single['generation']
      as String;
}

Future<List<Json>> _reports(DatabaseExecutor tx) async {
  final table = await tx.rawQuery(
    "SELECT 1 FROM sqlite_master WHERE type='table' AND name='reading_evidence'",
  );
  return table.isEmpty ? <Json>[] : tx.query('reading_evidence', orderBy: 'id');
}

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
  await _reports(tx),
  await _generation(tx),
  await ReadingTrash.pending(tx),
);
String _stamp(_Rows rows) => sha256
    .convert(
      utf8.encode(
        jsonEncode([rows.$1, rows.$2, rows.$3, rows.$4, rows.$5, rows.$6]),
      ),
    )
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
        bookFormats.contains(p.extension(name).toLowerCase()),
    '书库包含不支持的路径或格式',
  );
  return File(p.join(books.path, name));
}

String fileStamp(FileStat stat) =>
    '${stat.size}/${stat.modified.microsecondsSinceEpoch}/${stat.changed.microsecondsSinceEpoch}';

String _placeholder(String hash, String format) {
  check(RegExp(r'^[a-f0-9]{64}$').hasMatch(hash));
  return 'vault-$hash-${token()}$format';
}

/// Import can supply the exact bytes of a shelf-only book without a cloud
/// request. Only the authenticated content identifier may select its row.
Future<bool> fillCloudBook(
  Database db,
  Directory books,
  File source, {
  bool Function()? active,
  void Function(String)? onRestored,
}) async {
  final rows = await db.query(
    'tb_books',
    columns: ['id', 'file_path'],
    where: "is_deleted = 0 AND file_path LIKE 'file/vault-%'",
  );
  if (rows.isEmpty) return false;
  final digest = (await sha256.bind(source.openContent()).first).toString();
  for (final row in rows) {
    final path = row['file_path'] as String;
    if (!path.startsWith('file/vault-$digest-')) continue;
    final target = bookFile(books, path);
    await books.create(recursive: true);
    final stage = File('${target.path}.${token()}.tmp');
    try {
      await source.copyContent(stage);
      checkStable(
        (await sha256.bind(stage.openContent()).first).toString() == digest,
        '导入文件已变更',
      );
      final restored = await db.transaction((tx) async {
        final current = await tx.query(
          'tb_books',
          columns: ['id'],
          where: 'id = ? AND file_path = ? AND is_deleted = 0',
          whereArgs: [row['id'], path],
        );
        checkStable(current.length == 1, '书架发生变化，请重新导入');
        final type = await FileSystemEntity.type(
          target.path,
          followLinks: false,
        );
        if (type == FileSystemEntityType.notFound) {
          if (active?.call() == false) throw StateError('导入已停止');
          await stage.moveContent(target);
          return true;
        } else {
          checkStable(
            type == FileSystemEntityType.file &&
                (await sha256.bind(target.openContent()).first).toString() ==
                    digest,
            '本地已有不同版本，请先同步',
          );
        }
        return false;
      });
      if (restored) onRestored?.call(target.path);
      return true;
    } finally {
      if (await stage.exists()) await stage.delete();
    }
  }
  return false;
}

class LibrarySnapshot {
  final removedTimes = <String, String>{};
  LibrarySnapshot._(this.db, this.books, this.covers, this._snapshot);
  final Database db;
  final Directory books, covers;
  final _Rows _snapshot;
  String? get localRestore => _snapshot.$5;
  final _ids = <String, int>{};
  final paths = <String, dynamic>{};
  late Library library;

  Future<void> ensureCurrent() async {
    checkStable(
      _stamp(await db.transaction(_rows)) == _stamp(_snapshot),
      '本地书库在同步期间有变化，请再同步一次',
    );
  }

  /// Preserve the old row (including its notes and position) when external
  /// software replaces the file in place. Commit the journal link first so a
  /// crash on either side of the SQLite transaction is recoverable.
  Future<LibrarySnapshot> separateEditions(
    Json previous,
    Future<void> Function() persist,
  ) async {
    final moved = <int, String>{};
    for (final row in _snapshot.$1) {
      final path = row['file_path'] as String?;
      if (path == null || row['is_deleted'] == 1) continue;
      final prior = previous[path] as Json?;
      if (prior == null ||
          prior['hash'] == paths[path]?['hash'] ||
          (prior['id'] != null && prior['id'] != row['id'])) {
        continue;
      }
      final id = row['id'] as int;
      prior['id'] = id;
      final oldPath = 'file/${_placeholder(prior['hash'], p.extension(path))}';
      previous[oldPath] = {
        'hash': prior['hash'],
        'size': prior['size'],
        'id': id,
      };
      moved[id] = oldPath;
    }
    if (moved.isEmpty) return this;
    await persist();
    await db.transaction((tx) async {
      checkStable(
        _stamp(await _rows(tx)) == _stamp(_snapshot),
        '书架发生变化，请再同步一次',
      );
      final now = DateTime.now().toIso8601String();
      final hasMd5 = (await tx.rawQuery('PRAGMA table_info(tb_books)'))
          .any((r) => r['name'] == 'file_md5');
      for (final row in _snapshot.$1.where((r) => moved.containsKey(r['id']))) {
        final path = row['file_path'] as String;
        checkStable(
          fileStamp(await bookFile(books, path).stat()) == paths[path]['stamp'],
          '原书已更改',
        );
        final n = await tx.update(
          'tb_books',
          {'file_path': moved[row['id']], if (hasMd5) 'file_md5': null},
          where: 'id = ?',
          whereArgs: [row['id']],
        );
        checkStable(n == 1, '书架已更改');
        await tx.insert('tb_books', {
          'title': row['title'],
          'author': row['author'],
          'file_path': path,
          'is_deleted': 0,
          'last_read_position': '',
          'reading_percentage': 0,
          'create_time': now,
          'update_time': now,
        });
      }
    });
    final fresh = await captureLibrary(db, books, covers: covers);
    await fresh.project(previous);
    return fresh;
  }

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
      final binding = previous[path] as Json?;
      final old = binding?['id'] == null || binding?['id'] == row['id']
          ? binding
          : null;
      final String hash;
      final int size;
      if (type == FileSystemEntityType.notFound) {
        // Cloud-only rows still own their progress, notes and reading records.
        check(old != null, '缺少未同步的原书，请先从原存储下载仅在云端的书，或恢复本地文件后重试');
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
        size = await file.contentLength();
        hash = old?['stamp'] == stamp
            ? old!['hash'] as String
            : (await sha256.bind(file.openContent()).first).toString();
        checkStable(fileStamp(await file.stat()) == stamp, '原书正在修改，请稍后再同步');
        paths[path] = {'hash': hash, 'size': size, 'stamp': stamp};
      }
      ids[row['id']] = hash;
      paths[path]['id'] = row['id'];
      if (_ids.containsKey('book/$hash')) {
        // Existing duplicate rows share one original. Preserve local rows and
        // notes, use the oldest shelf record for metadata and any local bytes.
        final canonical = result['book/$hash']!;
        if (canonical.file == null && type == FileSystemEntityType.file) {
          result['book/$hash'] = (value: canonical.value, file: file);
        }
        continue;
      }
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
        final coverSize = await cover.contentLength();
        if (coverSize > 0 && format != null) {
          final digest = unchanged
              ? cached!['sha256'] as String
              : (await sha256.bind(cover.openContent()).first).toString();
          checkStable(fileStamp(await cover.stat()) == stamp, '封面正在修改，请稍后再同步');
          paths[path]['cover'] = {
            'path': coverPath,
            'stamp': stamp,
            'sha256': digest,
            'format': format,
          };
          add('cover/$hash', {
            'sha256': digest,
            'format': format,
            'size': coverSize,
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
      check(hash != null, '发现没有对应书籍的笔记，请检查本机书库');
      final key = 'note/$hash/${row['create_time']}/${row['cfi']}';
      _ids[key] = row['id'] as int;
      add(key, {for (final field in _noteFields) field: row[field]});
    }
    removedTimes.clear();
    for (final r in rows.$6) {
      final hash = ids[r['book_id']];
      if (hash != null && !deleted.contains(r['book_id'])) {
        removedTimes["report/$hash/${r['date']}"] = r['fingerprint'] as String;
      }
    }
    for (final row in rows.$3) {
      if (deleted.contains(row['book_id'])) continue;
      final hash = ids[row['book_id']];
      check(hash != null, '发现没有对应书籍的阅读时长，请检查本机书库');
      final key = 'report/$hash/${row['date']}';
      _ids[key] = row['id'] as int;
      add(key, {'date': row['date'], 'seconds': row['reading_time']});
    }
    for (final row in rows.$4) {
      if (!result.containsKey("book/${row['version']}")) continue;
      final report = EvidenceReport.fromJson(
        jsonDecode(row['payload'] as String),
      );
      check(
        report.version == row['version'] && report.id == row['id'],
        '报告版本校验失败',
      );
      add(report.key, report.toJson());
    }
    return library = result;
  }

  // Only apply authenticated, unambiguous records. Insert a normal bookshelf
  // row without creating a zero-byte placeholder the reader might try to open.
  Future<void> apply(
    Map<String, Json> changes,
    Map<String, File> receivedCovers,
    Future<void> Function() persistPaths, {
    Map<String, File> receivedBooks = const {},
  }) async {
    if (changes.isEmpty) return ensureCurrent();
    final created = <String, String>{};
    final now = DateTime.now().toIso8601String();
    for (final entry in changes.entries) {
      final key = entry.key;
      if (!key.startsWith('book/') || _ids.containsKey(key)) continue;
      final value = entry.value['value'];
      final format = value['format'] as String;
      check(bookFormats.contains(format.toLowerCase()), '不支持的原书格式');
      final name = _placeholder(key.substring(5), format);
      created[key] = name;
      paths['file/$name'] = {'hash': key.substring(5), 'size': value['size']};
    }
    // Make the association durable before committing the SQLite rows.
    if (created.isNotEmpty) await persistPaths();
    final installed = <String, File>{};
    final replaced = <String?>{};
    try {
      if (receivedBooks.isNotEmpty) {
        await books.create(recursive: true);
        check(
          await FileSystemEntity.type(books.path, followLinks: false) ==
              FileSystemEntityType.directory,
          '原书目录无效',
        );
        for (final entry in receivedBooks.entries) {
          final name = created[entry.key];
          check(name != null, '本机已有该书');
          final target = bookFile(books, 'file/$name');
          check(
            await FileSystemEntity.type(target.path, followLinks: false) ==
                FileSystemEntityType.notFound,
            '原书已存在',
          );
          installed[entry.key] = await entry.value.moveContent(target);
        }
      }
      for (final entry in receivedCovers.entries) {
        final format = changes[entry.key]!['value']['format'] as String;
        final file = await newCoverFile(covers, format);
        installed[entry.key] = await entry.value.moveContent(file);
      }
      await db.transaction((tx) async {
        checkStable(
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
          if (parts.first == 'report') {
            if (entry.value['value'] == null) {
              final row = _snapshot.$3.singleWhere(
                (r) => r['id'] == _ids[key] && r['book_id'] == id,
              );
              await ReadingTrash.remove(tx, [row], local: false);
              continue;
            }
            await ReadingTrash.replaced(tx, id, entry.value['value']['date']);
          }
          final v = entry.value['value'] as Json;
          if (parts.first == 'evidence') {
            final report = EvidenceReport.fromJson(v);
            check(report.key == key, '报告与原书版本不匹配');
            await EvidenceStore.save(tx, report);
            continue;
          }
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
