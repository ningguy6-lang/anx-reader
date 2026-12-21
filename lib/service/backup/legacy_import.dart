part of 'local_backup.dart';

typedef OriginalBook = ({
  int id,
  String title,
  String author,
  String format,
  int notes,
});
typedef OriginalResult = ({
  int addedBooks,
  int addedNotes,
  int missing,
  int mismatched,
  int missingCovers,
  int existing,
  int reused,
});

// Read the intersection of an original Anx schema and our allowlist. Table
// and column identifiers always come from constants below, never the server.
Future<Json> _originalSnapshot(Database db, Set<Object?> tables) async {
  Future<List<Json>> rows(
    String table,
    List<String> fields, {
    List<String> requiredFields = const [],
  }) async {
    if (!tables.contains(table)) return [];
    final columns = (await db.rawQuery('PRAGMA table_info($table)'))
        .map((row) => row['name'])
        .toSet();
    if (!columns.containsAll(requiredFields)) return [];
    return db.query(
      table,
      columns: fields.where(columns.contains).toList(),
      where: columns.contains('is_deleted') ? 'COALESCE(is_deleted,0)=0' : null,
      orderBy: columns.contains('id') ? 'id' : null,
    );
  }

  String text(Object? value) => value is String ? value : '';
  String? time(Object? value) =>
      DateTime.tryParse(text(value)) != null ? value as String : null;
  num number(Object? value) => value is num && value.isFinite ? value : 0;
  final now = DateTime.now().toIso8601String();
  final books = <Json>[];
  final ids = <int>{};
  var skipped = 0, skippedNotes = 0;
  for (final r in await rows(
    'tb_books',
    ['id', 'file_path', 'cover_path', 'file_md5', 'group_id', ..._bookFields],
    requiredFields: ['id', 'file_path'],
  )) {
    final file = legacyAsset(r['file_path'], cover: false);
    final id = r['id'];
    if (id is! int || id <= 0 || file == null || !ids.add(id)) {
      skipped++;
      continue;
    }
    final title = text(r['title']).trim();
    final created = time(r['create_time']) ?? time(r['update_time']) ?? now;
    books.add({
      'id': id,
      'file_path': file,
      'cover_path': legacyAsset(r['cover_path'], cover: true),
      'file_md5': text(r['file_md5']).toLowerCase(),
      'title': title.isEmpty ? p.posix.basenameWithoutExtension(file) : title,
      'author': text(r['author']),
      'description': text(r['description']),
      'group_id': r['group_id'] is int ? r['group_id'] : 0,
      'last_read_position': text(r['last_read_position']),
      'reading_percentage': number(r['reading_percentage']).clamp(0, 1),
      'rating': number(r['rating']).clamp(0, 5),
      'create_time': created,
      'update_time': time(r['update_time']) ?? created,
    });
  }
  check(
    books.isNotEmpty,
    skipped == 0 ? '原版书架为空或缺少书籍表，请尝试其他数据库版本。' : '原版书库中没有路径和格式受支持的书。',
  );

  final notes = <Json>[];
  for (final r in await rows(
    'tb_notes',
    ['book_id', ..._noteFields],
    requiredFields: ['book_id'],
  )) {
    if (!ids.contains(r['book_id'])) continue;
    final cfi = text(r['cfi']);
    final type = text(r['type']);
    if (cfi.trim().isEmpty ||
        !{'', 'highlight', 'underline', 'bookmark'}.contains(type)) {
      skippedNotes++;
      continue;
    }
    final color = text(r['color']).replaceFirst('#', '');
    final created = time(r['create_time']) ?? time(r['update_time']);
    notes.add({
      'book_id': r['book_id'],
      'content': text(r['content']),
      'reader_note': r['reader_note'] is String ? r['reader_note'] : null,
      'chapter': text(r['chapter']),
      'cfi': cfi,
      'type': type.isEmpty ? 'highlight' : type,
      'color': RegExp(r'^[0-9a-fA-F]{6}([0-9a-fA-F]{2})?$').hasMatch(color)
          ? color
          : 'FFEB3B',
      'create_time': created,
      'update_time': time(r['update_time']) ?? created,
    });
  }
  final folders = <Json>[];
  final folderIds = <int>{};
  for (final r in await rows(
    'tb_groups',
    ['id', 'name', 'parent_id'],
    requiredFields: ['id', 'name'],
  )) {
    final id = r['id'];
    final name = text(r['name']).trim();
    if (id is int && id > 0 && name.isNotEmpty && folderIds.add(id)) {
      folders.add({
        'id': id,
        'name': name,
        'parent_id': r['parent_id'] is int ? r['parent_id'] : 0,
      });
    }
  }
  final times = <Json>[];
  for (final r in await rows(
    'tb_reading_time',
    ['book_id', 'date', 'reading_time'],
    requiredFields: ['book_id', 'date', 'reading_time'],
  )) {
    if (ids.contains(r['book_id']) &&
        time(r['date']) != null &&
        r['reading_time'] is int &&
        r['reading_time'] >= 0) {
      times.add(r);
    }
  }

  // Original tag and book-tag rows use sentinels 1 and 2 in tb_styles.
  // Never load fonts, engine preferences or other style rows.
  final tags = <Json>[], links = <Json>[];
  final tagIds = <int>{};
  for (final r in await rows(
    'tb_styles',
    ['id', 'font_size', 'font_family', 'line_height', 'letter_spacing'],
    requiredFields: [
      'id',
      'font_size',
      'font_family',
      'line_height',
      'letter_spacing',
    ],
  )) {
    final name = text(r['font_family']).trim();
    if (r['font_size'] == 1 &&
        r['id'] is int &&
        name.isNotEmpty &&
        tagIds.add(r['id'])) {
      tags.add({
        'id': r['id'],
        'name': name,
        'color': r['line_height'] == null ? null : number(r['line_height']),
      });
    } else if (r['font_size'] == 2 && ids.contains(r['line_height'])) {
      links.add({
        'book_id': (r['line_height'] as num).toInt(),
        'tag_id': number(r['letter_spacing']).toInt(),
      });
    }
  }
  links.removeWhere((r) => !tagIds.contains(r['tag_id']));
  return {
    'format': _format,
    'books': books,
    'notes': notes,
    'times': times,
    'folders': folders,
    'tags': tags,
    'links': links,
    'reports': <Json>[],
    'skipped': skipped,
    'skippedNotes': skippedNotes,
  };
}

class OriginalLibrary {
  OriginalLibrary._(this._backup, this._source, this._data) {
    final count = <int, int>{};
    for (final r in _rows(_data, 'notes')) {
      count.update(r['book_id'], (n) => n + 1, ifAbsent: () => 1);
    }
    books = List.unmodifiable([
      for (final row in _rows(_data, 'books'))
        (
          id: row['id'] as int,
          title: row['title'] as String,
          author: row['author'] as String,
          format: p.extension(row['file_path']).substring(1).toUpperCase(),
          notes: count[row['id']] ?? 0,
        ),
    ]);
  }
  final LocalBackup _backup;
  final LegacyWebDav _source;
  final Json _data;
  late final List<OriginalBook> books;
  int get skipped => _data['skipped'];
  int get skippedNotes => _data['skippedNotes'];

  static Future<OriginalLibrary> read(
    LocalBackup backup,
    LegacyWebDav source,
    String database,
  ) => backup._scoped((work) async {
    final file = File(p.join(work.path, 'original.db'));
    await source.database(database, file);
    try {
      final data = await _readLegacy(file, originalCloud: true);
      return OriginalLibrary._(backup, source, data);
    } on DatabaseException {
      throw VaultFailure('无法读取这个版本的原版书库，请尝试其他数据库文件。');
    }
  });

  // File names and titles can narrow the search, never establish identity.
  // Recheck the actual bytes against the original app's file checksum. Only
  // stage an independent copy, as the merge owns and may rename staged files.
  Future<bool> _reuseOriginal(Json row, String checksum, File target) async {
    final candidates = await _backup.db.query(
      'tb_books',
      columns: ['file_path'],
      where: 'is_deleted=0 AND (lower(file_md5)=? OR title=? OR file_path=?)',
      whereArgs: [checksum, row['title'], row['file_path']],
    );
    if (candidates.isEmpty) return false;
    await _safeDir(_backup.books);
    for (final candidate in candidates) {
      check(!_source.closed, '已取消导入');
      final name = candidate['file_path'];
      if (name is! String || legacyAsset(name, cover: false) != name) continue;
      final file = bookFile(_backup.books, name);
      if (await FileSystemEntity.type(file.path, followLinks: false) !=
          FileSystemEntityType.file) {
        continue;
      }
      if ((await md5.bind(file.openContent()).first).toString() != checksum) {
        continue;
      }
      final before = fileStamp(await file.stat());
      await file.copyContent(target);
      checkStable(before == fileStamp(await file.stat()), _changed);
      return true;
    }
    return false;
  }

  /// Only selected books and their ancestors / linked tags enter the same
  /// transactional merge path as a local backup. No old IDs are installed.
  Future<OriginalResult> merge(
    Set<int> selected, {
    bool includeNotes = true,
    bool includeProgress = true,
    void Function(int done, int total)? progress,
    void Function()? applying,
  }) => _backup._scoped((work) async {
    final wanted = _rows(
      _data,
      'books',
    ).where((r) => selected.contains(r['id'])).toList();
    check(wanted.isNotEmpty && wanted.length == selected.length, '请选择要导入的书');
    final files = <String, File>{};
    final verified = <int, String>{};
    final chosen = <Json>[];
    var missing = 0,
        reused = 0,
        mismatched = 0,
        missingCovers = 0,
        addedBooks = 0,
        addedNotes = 0;
    for (var i = 0; i < wanted.length; i++) {
      check(!_source.closed, '已取消导入');
      progress?.call(i, wanted.length);
      final row = wanted[i];
      final name = row['file_path'] as String;
      final file = File(
        p.join(work.path, 'object-original-$i${p.extension(name)}'),
      );
      final checksum = row['file_md5'] as String;
      final hasChecksum = RegExp(r'^[a-f0-9]{32}$').hasMatch(checksum);
      if (hasChecksum && await _reuseOriginal(row, checksum, file)) {
        reused++;
      } else if (!await _source.asset(name, file, cover: false)) {
        missing++;
        continue;
      }
      if (hasChecksum &&
          (await md5.bind(file.openContent()).first).toString() != checksum) {
        mismatched++;
        continue;
      }
      if (hasChecksum) verified[row['id']] = checksum;
      // Unique temporary keys also handle two old rows referencing one path.
      final art = row['cover_path'] as String?;
      final coverKey = art == null ? null : 'cover/$i${p.extension(art)}';
      if (art != null) {
        final target = File(
          p.join(work.path, 'object-art-$i${p.extension(art)}'),
        );
        if (await _source.asset(art, target, cover: true) &&
            await coverFormat(target) != null) {
          files[coverKey!] = target;
        } else {
          missingCovers++;
        }
      }
      files['file/$i${p.extension(name)}'] = file;
      chosen.add({
        ...row,
        'file_path': 'file/$i${p.extension(name)}',
        'cover_path': coverKey,
        if (!includeProgress) ...{
          'last_read_position': '',
          'reading_percentage': 0.0,
        },
      });
    }
    check(!_source.closed, '已取消导入');
    check(chosen.isNotEmpty, '原书缺失 $missing 本，校验不符 $mismatched 本，未修改本机书库。');
    final ids = chosen.map((r) => r['id']).toSet();
    final folders = {for (final r in _rows(_data, 'folders')) r['id']: r};
    final used = <int>{};
    for (final r in chosen) {
      var id = r['group_id'] as int;
      while (folders.containsKey(id) && used.add(id)) {
        id = folders[id]!['parent_id'] as int;
      }
    }
    final links = _rows(
      _data,
      'links',
    ).where((r) => ids.contains(r['book_id'])).toList();
    final tags = links.map((r) => r['tag_id']).toSet();
    final incoming = await _Catalog.collect({
      'format': _format,
      'books': chosen,
      'links': links,
      'reports': <Json>[],
      'folders': [for (final id in used) folders[id]!],
      'tags': _rows(
        _data,
        'tags',
      ).where((r) => tags.contains(r['id'])).toList(),
      'notes': _rows(
        _data,
        'notes',
      ).where((r) => includeNotes && ids.contains(r['book_id'])).toList(),
      'times': _rows(
        _data,
        'times',
      ).where((r) => includeProgress && ids.contains(r['book_id'])).toList(),
    }, files);
    incoming.verifiedMd5.addAll(verified);
    await incoming.sealCatalog();
    await incoming.validate();
    check(!_source.closed, '已取消导入');
    applying?.call();
    await _backup._import(
      incoming,
      (_) async => RestoreMode.merge,
      onMerge: (write) {
        check(!_source.closed, '已取消导入');
        addedBooks = write.addedBooks;
        addedNotes = write.addedNotes;
      },
    );
    return (
      addedBooks: addedBooks,
      addedNotes: addedNotes,
      missing: missing,
      mismatched: mismatched,
      missingCovers: missingCovers,
      reused: reused,
      existing: chosen.length - addedBooks,
    );
  });
}
