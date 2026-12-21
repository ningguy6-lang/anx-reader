import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../../models/book.dart';
import '../../models/book_note.dart';
import '../../models/shelf_tree.dart';
import '../../models/tb_group.dart';
import '../book_cover.dart';
import '../local_library/files.dart';
import '../reading/evidence_report.dart';
import '../vault/book_object.dart';
import '../vault/device_store.dart';
import '../vault/key.dart';
import '../vault/library.dart';
import '../vault/transport.dart';
import '../vault/vault.dart';
import '../vault/vault_cipher.dart';
import 'backup_archive.dart';
import 'legacy_webdav.dart';
import 'schedule.dart';

part 'local_history.dart';
part 'legacy_import.dart';

enum RestoreMode { merge, replace }

typedef BackupExport = ({
  BackupInfo info,
  Future<bool> Function({
    required PasswordCipher? master,
    required Future<bool> Function(File) save,
  })
  write,
});
typedef BackupInfo = ({
  int books,
  int skipped,
  int notes,
  int folders,
  int bytes,
});
typedef RestorePreview = ({BackupInfo backup, int currentBooks, bool legacy});

const _invalid = '书库备份缺少必要数据或校验失败';
const _changed = '本机书库已发生变化，请重新操作';
const _format = 'anx-reader-library-v1';

const _bookFields = [
  'title',
  'author',
  'description',
  'rating',
  'last_read_position',
  'reading_percentage',
  'create_time',
  'update_time',
];
const _noteFields = [
  'content',
  'reader_note',
  'cfi',
  'chapter',
  'type',
  'color',
  'create_time',
  'update_time',
];

Json _fields(Json row, List<String> names) => {
  for (final key in names) key: row[key],
};
List<Json> _rows(Json data, String name) => (data[name] as List).cast<Json>();

// Never copy an active database or serialize preferences, credentials, cloud
// journals or AI chat. Read all related records at a single SQLite snapshot.
Future<Json> _snapshot(DatabaseExecutor tx) async {
  const live = 'SELECT id FROM tb_books WHERE is_deleted=0';
  final evidence = await tx.rawQuery(
    "SELECT 1 FROM sqlite_master WHERE name='reading_evidence' AND type='table'",
  );
  return {
    'format': _format,
    'books': await tx.query(
      'tb_books',
      columns: ['id', 'file_path', 'cover_path', 'group_id', ..._bookFields],
      where: 'is_deleted=0',
      orderBy: 'id',
    ),
    'folders': await tx.query(
      'tb_groups',
      columns: ['id', 'name', 'parent_id'],
      where: 'id>0 AND is_deleted=0',
      orderBy: 'id',
    ),
    'notes': await tx.query(
      'tb_notes',
      columns: ['book_id', ..._noteFields],
      where: 'book_id IN ($live)',
      orderBy: 'id',
    ),
    'times': await tx.query(
      'tb_reading_time',
      columns: ['book_id', 'date', 'reading_time'],
      where: 'book_id IN ($live)',
      orderBy: 'id',
    ),
    'tags': await tx.rawQuery(
      'SELECT id,font_family AS name,line_height AS color FROM tb_styles WHERE font_size=1 AND font_family IS NOT NULL ORDER BY id',
    ),
    'links': await tx.rawQuery(
      'SELECT CAST(line_height AS INTEGER) AS book_id,CAST(letter_spacing AS INTEGER) AS tag_id FROM tb_styles WHERE font_size=2 AND line_height IN ($live) AND letter_spacing IN (SELECT id FROM tb_styles WHERE font_size=1 AND font_family IS NOT NULL) ORDER BY id',
    ),
    'reports': evidence.isEmpty
        ? <Json>[]
        : await tx.query(
            'reading_evidence',
            columns: ['id', 'version', 'payload'],
            orderBy: 'id',
          ),
  };
}

Future<Json> _readLegacy(File database, {bool originalCloud = false}) async {
  final db = await databaseFactory.openDatabase(
    database.path,
    options: OpenDatabaseOptions(readOnly: true, singleInstance: false),
  );
  try {
    await db.execute('PRAGMA trusted_schema=OFF');
    final tables = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type='table' AND upper(sql) LIKE 'CREATE TABLE %'",
    );
    final names = tables.map((r) => r['name']).toSet();
    if (originalCloud) return await _originalSnapshot(db, names);
    check(
      names.containsAll([
        'tb_books',
        'tb_groups',
        'tb_notes',
        'tb_reading_time',
        'tb_styles',
      ]),
      _invalid,
    );
    return await _snapshot(db);
  } finally {
    await db.close();
  }
}

Future<String> _hash(File file) async =>
    (await sha256.bind(file.openContent()).first).toString();

Future<void> _safeDir(Directory dir) async {
  await dir.create(recursive: true);
  check(
    await FileSystemEntity.type(dir.path, followLinks: false) ==
        FileSystemEntityType.directory,
    '书库文件夹无效',
  );
}

class _Catalog {
  _Catalog(this.data, this.files, this.skipped);
  final Json data;
  final Map<String, File> files;
  final int skipped;
  // Populated only after checking the actual original bytes. Never hydrate
  // this map from a user-supplied backup manifest.
  final verifiedMd5 = <int, String>{};
  List<Json> get books => _rows(data, 'books');
  BackupInfo get info => (
    books: books.length,
    skipped: skipped,
    notes: _rows(data, 'notes').length,
    folders: _rows(data, 'folders').length,
    bytes: files.values.fold(0, (n, file) => n + file.displayLengthSync()),
  );

  // Reduce a database snapshot to complete local originals. Never download
  // placeholders or export orphan notes as if their book had been included.
  static Future<_Catalog> collect(
    Json snapshot,
    Map<String, File> local,
  ) async {
    final books = <Json>[];
    final ids = <int>{};
    final files = <String, File>{};
    for (final row in _rows(snapshot, 'books')) {
      final original = local[row['file_path']];
      if (original == null) continue;
      final id = row['id'] as int;
      final name = 'file/$id${p.extension(original.path).toLowerCase()}';
      files[name] = original;
      final cover = local[row['cover_path']];
      final ext = cover == null ? null : await coverFormat(cover);
      final art = ext == null ? null : 'cover/$id$ext';
      if (art != null) files[art] = cover!;
      ids.add(id);
      books.add({...row, 'file_path': name, 'cover_path': art});
    }
    final skipped = _rows(snapshot, 'books').length - books.length;
    check(
      books.isNotEmpty,
      skipped > 0 ? '没有已下载的原书，请先下载需要备份的书籍' : '书架为空，暂无可导出的书籍',
    );
    return _Catalog(
      {
        ...snapshot,
        'books': books,
        'skipped': skipped,
        for (final key in ['notes', 'times', 'links'])
          key: _rows(
            snapshot,
            key,
          ).where((r) => ids.contains(r['book_id'])).toList(),
      },
      files,
      skipped,
    );
  }

  Future<void> sealCatalog({Map<String, String> reuse = const {}}) async {
    final hashes = <String, String>{};
    for (final e in files.entries) {
      check(await e.value.contentLength() > 0, _invalid);
      hashes[e.key] = reuse[e.key] ?? await _hash(e.value);
    }
    data['hashes'] = hashes;
    final versions = hashes.entries
        .where((e) => e.key.startsWith('file/'))
        .map((e) => e.value)
        .toSet();
    data['reports'] = [
      for (final row in _rows(data, 'reports'))
        if (versions.contains(row['version']))
          EvidenceReport.fromJson(jsonDecode(row['payload'])).toJson(),
    ];
  }

  static Future<_Catalog> load(Unpacked archive) async {
    if (archive.catalog == null) {
      final snapshot = await _readLegacy(
        archive.entries.remove(legacyDatabase)!,
      );
      final value = await collect(snapshot, archive.entries);
      check(value.skipped == 0, '旧备份缺少原书，未导入');
      await value.sealCatalog();
      await value.validate();
      return value;
    }
    final data = archive.catalog!;
    check(data['format'] == _format, _invalid);
    final result = _Catalog(data, archive.entries, data['skipped'] as int);
    for (final e in result.files.entries) {
      check(
        await e.value.contentLength() > 0 &&
            await _hash(e.value) == result.digest(e.key),
        _invalid,
      );
    }
    await result.validate();
    return result;
  }

  String digest(String key) => data['hashes'][key] as String;

  Future<void> validate() async {
    final ids = <int>{}, versions = <String>{}, paths = <String>{};
    check(books.isNotEmpty && skipped >= 0, _invalid);
    for (final row in books) {
      final b = Book.fromDb(row);
      final file = b.filePath;
      check(
        ids.add(b.id) &&
            b.id > 0 &&
            file.startsWith('file/') &&
            files.containsKey(file),
        _invalid,
      );
      paths.add(file);
      versions.add(digest(file));
      if (b.coverPath.isNotEmpty) {
        final cover = files[b.coverPath];
        check(
          b.coverPath.startsWith('cover/') &&
              cover != null &&
              await coverFormat(cover) != null,
          _invalid,
        );
        paths.add(b.coverPath);
      }
    }
    check(
      paths.length == files.length &&
          paths.length == (data['hashes'] as Map).length,
      _invalid,
    );
    final folders = <int>{}, tags = <int>{};
    for (final r in _rows(data, 'folders')) {
      check(
        folders.add(r['id'] as int) &&
            r['id'] > 0 &&
            (r['name'] as String).trim().isNotEmpty &&
            (r['parent_id'] == null || r['parent_id'] is int),
        _invalid,
      );
    }
    for (final r in _rows(data, 'tags')) {
      check(
        tags.add(r['id'] as int) &&
            r['name'] is String &&
            (r['color'] == null || r['color'] is num),
        _invalid,
      );
    }
    for (final r in _rows(data, 'links')) {
      check(ids.contains(r['book_id']) && tags.contains(r['tag_id']), _invalid);
    }
    for (final row in _rows(data, 'notes')) {
      final note = BookNote.fromDb(row);
      check(
        ids.contains(note.bookId) &&
            row['cfi'] is String &&
            (row['create_time'] == null || note.createTime != null),
        _invalid,
      );
    }
    for (final r in _rows(data, 'times')) {
      check(
        ids.contains(r['book_id']) &&
            DateTime.tryParse(r['date'] as String) != null &&
            r['reading_time'] is int &&
            r['reading_time'] >= 0,
        _invalid,
      );
    }
    for (final report in _rows(data, 'reports')) {
      check(
        versions.contains(EvidenceReport.fromJson(report).version),
        _invalid,
      );
    }
  }
}

class LocalBackup {
  LocalBackup(this.db, this.root);
  final Database db;
  final Directory root;
  Directory get books => Directory(p.join(root.path, 'file'));
  Directory get covers => Directory(p.join(root.path, 'cover'));

  Future<T> _scoped<T>(Future<T> Function(Directory) run) async {
    final work = await root.createTemp('.anx-transfer-');
    try {
      return await run(work);
    } finally {
      if (await work.exists()) await work.delete(recursive: true);
    }
  }

  Future<Map<String, File>> _files(Json snapshot) async {
    await _safeDir(books);
    await _safeDir(covers);
    final result = <String, File>{};
    for (final row in _rows(snapshot, 'books')) {
      final name = row['file_path'] as String;
      final file = bookFile(books, name);
      final type = await FileSystemEntity.type(file.path, followLinks: false);
      check(
        type == FileSystemEntityType.file ||
            type == FileSystemEntityType.notFound,
        '原书路径无效',
      );
      if (type == FileSystemEntityType.file) result[name] = file;
      final cover = await localCover(covers, row['cover_path']);
      if (cover != null) result[row['cover_path']] = cover;
    }
    return result;
  }

  String _stamp(Map<String, File> files) => hashOf({
    for (final e in files.entries) e.key: fileStamp(e.value.statSync()),
  });

  /// Keep the exact previewed snapshot across the system dialogs. Recheck
  /// both the database and file versions before delivering the archive.
  Future<BackupExport> prepareExport() async {
    final snapshot = await db.transaction(_snapshot);
    final files = await _files(snapshot);
    final stamp = _stamp(files);
    final catalog = await _Catalog.collect(snapshot, files);
    return (
      info: catalog.info,
      write:
          ({
            required PasswordCipher? master,
            required Future<bool> Function(File) save,
          }) => _scoped((work) async {
            await catalog.sealCatalog();
            await catalog.validate();
            final zip = await packBackup(
              work,
              catalog.data,
              catalog.files,
              master: master,
            );
            checkStable(
              stamp == _stamp(await _files(snapshot)) &&
                  hashOf(snapshot) == hashOf(await db.transaction(_snapshot)),
              _changed,
            );
            return save(zip);
          }),
    );
  }

  Future<RestoreMode?> restore(
    File source, {
    String? password,
    PasswordCipher? master,
    required Future<RestoreMode?> Function(RestorePreview) choose,
  }) => _scoped((work) async {
    final archive = await unpackBackup(source, work, password, master: master);
    final incoming = await _Catalog.load(archive);
    return _import(incoming, choose, legacy: archive.catalog == null);
  });

  Future<RestoreMode?> _import(
    _Catalog incoming,
    Future<RestoreMode?> Function(RestorePreview) choose, {
    bool legacy = false,
    void Function(_Restore)? onMerge,
  }) async {
    final before = await db.transaction(_snapshot);
    final files = await _files(before);
    final stamp = _stamp(files);
    final mode = await choose((
      backup: incoming.info,
      currentBooks: _rows(before, 'books').length,
      legacy: legacy,
    ));
    if (mode == null) return null;
    final replace = mode == RestoreMode.replace;
    final known = <String, Json>{};
    if (!replace) {
      for (final row in _rows(before, 'books')) {
        final path = row['file_path'] as String;
        final file = files[path];
        // A cloud placeholder carries an authenticated content ID, not a title.
        final hash = file != null
            ? await _hash(file)
            : RegExp(r'^file/vault-([a-f0-9]{64})-').firstMatch(path)?.group(1);
        if (hash != null) known.putIfAbsent(hash, () => row);
      }
    }
    final installed = <File>[];
    try {
      checkStable(stamp == _stamp(await _files(before)), _changed);
      await db.transaction((tx) async {
        checkStable(hashOf(before) == hashOf(await _snapshot(tx)), _changed);
        if (replace) await _clearLibrary(tx);
        final write = _Restore(
          tx,
          incoming,
          replace ? null : before,
          known,
          {...files},
          installed,
          books,
          covers,
        );
        await write.apply();
        onMerge?.call(write);
      });
    } catch (_) {
      for (final file in installed) {
        if (await file.exists()) await file.delete();
      }
      rethrow;
    }
    // Old files are never touched until SQLite has committed. Keep any path
    // still referenced by the trash or a concurrent library operation.
    if (replace) {
      for (final e in files.entries) {
        try {
          final used = await db.query(
            'tb_books',
            columns: ['id'],
            where: 'file_path=? OR cover_path=?',
            whereArgs: [e.key, e.key],
            limit: 1,
          );
          if (used.isEmpty && await e.value.exists()) await e.value.delete();
        } on FileSystemException {
          // A stale unreferenced file does not invalidate a committed restore.
        }
      }
    }
    return mode;
  }

  Future<void> _clearLibrary(Transaction tx) async {
    const live = 'SELECT id FROM tb_books WHERE is_deleted=0';
    await tx.delete('tb_notes', where: 'book_id IN ($live)');
    await tx.delete('tb_reading_time', where: 'book_id IN ($live)');
    await tx.delete('tb_styles', where: 'font_size IN (1,2)');
    await tx.delete('tb_books', where: 'is_deleted=0');
    await tx.delete('tb_groups', where: 'id>0');
    await EvidenceStore.ensure(tx);
    await tx.delete('reading_evidence');
    await markLocalRestore(tx);
  }
}

// Incoming IDs are foreign. Only locally issued IDs and filenames are used.
class _Restore {
  _Restore(
    this.tx,
    this.incoming,
    this.existing,
    this.known,
    this.local,
    this.installed,
    this.books,
    this.covers,
  );
  final Transaction tx;
  final _Catalog incoming;
  final Json? existing;
  final Map<String, Json> known;
  final Map<String, File> local;
  final List<File> installed;
  final Directory books, covers;
  final ids = <int, int>{}, folders = <int, int>{0: 0};
  int addedBooks = 0, addedNotes = 0;
  List<Json> old(String name) => existing == null ? [] : _rows(existing!, name);
  List<Json> rows(String name) => _rows(incoming.data, name);

  Future<void> apply() async {
    await _folders();
    await _books();
    await _tags();
    final notes = {for (final r in old('notes')) _noteKey(r['book_id'], r)};
    for (final r in rows('notes')) {
      final id = ids[r['book_id']]!;
      if (notes.add(_noteKey(id, r))) {
        await tx.insert('tb_notes', {
          'book_id': id,
          ..._fields(r, _noteFields),
        });
        addedNotes++;
      }
    }
    for (final r in rows('times')) {
      final id = ids[r['book_id']]!;
      final date = r['date'] as String;
      final seconds = r['reading_time'] as int;
      final current = await tx.query(
        'tb_reading_time',
        where: 'book_id=? AND date(date)=date(?)',
        whereArgs: [id, date],
        limit: 1,
      );
      if (current.isEmpty) {
        await tx.insert('tb_reading_time', {
          'book_id': id,
          'date': date,
          'reading_time': seconds,
        });
      } else if (seconds > (current.single['reading_time'] as int)) {
        await tx.update(
          'tb_reading_time',
          {'reading_time': seconds},
          where: 'id=?',
          whereArgs: [current.single['id']],
        );
      }
    }
    for (final report in rows('reports')) {
      await EvidenceStore.save(tx, EvidenceReport.fromJson(report));
    }
  }

  Object _noteKey(int id, Json r) =>
      const {'highlight', 'underline', 'bookmark'}.contains(r['type'])
      ? (id, r['cfi'])
      : (id, r['cfi'], r['create_time']);

  Future<void> _folders() async {
    final tree = ShelfTree([
      for (final r in rows('folders'))
        TbGroup(id: r['id'], name: r['name'], parentId: r['parent_id']),
    ]);
    final byName = {
      for (final r in old('folders'))
        (r['parent_id'] ?? 0, (r['name'] as String).trim().toLowerCase()):
            r['id'] as int,
    };
    final parents = [0];
    final now = DateTime.now().toIso8601String();
    for (var i = 0; i < parents.length; i++) {
      final parent = folders[parents[i]]!;
      for (final group in tree.childrenOf(parents[i])) {
        final key = (parent, group.name.trim().toLowerCase());
        folders[group.id] = byName[key] ??= await tx.insert('tb_groups', {
          'name': group.name,
          'parent_id': parent,
          'create_time': now,
          'update_time': now,
        });
        parents.add(group.id);
      }
    }
  }

  Future<String> _install(String name) async {
    final original = name.startsWith('file/');
    final ext = p.extension(name).toLowerCase();
    final path = original
        ? 'file/local-${token()}$ext'
        : 'cover/local-${token()}$ext';
    final target = original
        ? bookFile(books, path)
        : File(p.join(covers.path, p.basename(path)));
    check(
      await FileSystemEntity.type(target.path, followLinks: false) ==
          FileSystemEntityType.notFound,
      _changed,
    );
    final file = await incoming.files[name]!.moveContent(target);
    installed.add(file);
    local[path] = file;
    return path;
  }

  Future<void> _books() async {
    for (final r in incoming.books) {
      final original = r['file_path'] as String;
      final hash = incoming.digest(original);
      final match = known[hash];
      final art = r['cover_path'] as String?;
      final values = <String, Object?>{};
      if (match == null || !local.containsKey(match['file_path'])) {
        values['file_path'] = await _install(original);
      }
      if (art != null &&
          (match == null || !local.containsKey(match['cover_path']))) {
        values['cover_path'] = await _install(art);
      }
      final int id;
      if (match == null) {
        id = await tx.insert('tb_books', {
          ..._fields(r, _bookFields),
          if (incoming.verifiedMd5.containsKey(r['id']))
            'file_md5': incoming.verifiedMd5[r['id']],
          'group_id': folders[r['group_id']] ?? 0,
          'is_deleted': 0,
          'cover_path': '',
          ...values,
        });
        addedBooks++;
      } else {
        id = match['id'];
        if (values.isNotEmpty) {
          await tx.update('tb_books', values, where: 'id=?', whereArgs: [id]);
        }
      }
      known[hash] = {...?match, ...values, 'id': id};
      ids[r['id'] as int] = id;
    }
  }

  Future<void> _tags() async {
    final names = {
      for (final r in old('tags'))
        (r['name'] as String).toLowerCase(): r['id'] as int,
    };
    final tags = <int, int>{};
    for (final r in rows('tags')) {
      final name = r['name'] as String;
      tags[r['id']] = names[name.toLowerCase()] ??= await tx.insert(
        'tb_styles',
        {'font_size': 1.0, 'font_family': name, 'line_height': r['color']},
      );
    }
    final links = {for (final r in old('links')) (r['book_id'], r['tag_id'])};
    for (final r in rows('links')) {
      final book = ids[r['book_id']]!, tag = tags[r['tag_id']]!;
      if (links.add((book, tag))) {
        await tx.insert('tb_styles', {
          'font_size': 2.0,
          'line_height': book.toDouble(),
          'letter_spacing': tag.toDouble(),
        });
      }
    }
  }
}
