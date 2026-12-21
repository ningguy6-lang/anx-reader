import 'package:sqflite/sqflite.dart';
import 'package:anx_reader/dao/base_dao.dart';
import 'package:anx_reader/dao/book_id_filter.dart';
import 'package:anx_reader/models/book_note.dart';

class BookNoteDao extends BaseDao {
  BookNoteDao();

  static const String table = 'tb_notes';

  /// Annotation types for highlight/underline notes (excludes book reviews)
  static const List<String> annotationTypes = [
    'highlight',
    'underline',
    'bookmark',
  ];

  /// Helper to build type filter SQL
  static String get _typeFilter =>
      "type IN ('${annotationTypes.join("', '")}')";

  Future<BookNote?> _find(DatabaseExecutor tx, BookNote target) async {
    if (target.cfi.trim().isEmpty) throw StateError('Missing note range');
    final rows = await tx.query(
      table,
      where:
          'book_id = ? AND cfi = ? AND $_typeFilter${target.id == null ? '' : ' AND id = ?'}',
      whereArgs: [target.bookId, target.cfi, if (target.id != null) target.id],
      limit: 2,
    );
    if (rows.length > 1 || (rows.isEmpty && target.id != null)) {
      throw StateError('Note changed or ambiguous range');
    }
    return rows.isEmpty ? null : BookNote.fromDb(rows.single);
  }

  // A selection without an id can still be an existing annotation.
  Future<BookNote?> resolve(BookNote target) async =>
      _find(await database, target);

  Future<BookNote> commit(
    BookNote original, {
    String? color,
    String? type,
    String? thought,
    String? content,
    bool onlyIfMissing = false,
  }) async => (await database).transaction((tx) async {
    final current = await _find(tx, original);
    if (onlyIfMissing && current != null) return current;
    if (original.id != null && current?.createTime != original.createTime) {
      throw StateError('Note identity changed');
    }
    final values = <String, Object?>{};
    void field(String key, String? next, String? before, String? stored) {
      if (next == null || next == stored) return;
      if (current != null &&
          stored != before &&
          (original.id != null || key == 'reader_note')) {
        throw StateError('Concurrent note edit');
      }
      values[key] = next;
    }

    field('color', color, original.color, current?.color);
    field('type', type, original.type, current?.type);
    field('reader_note', thought, original.readerNote, current?.readerNote);
    field('content', content, original.content, current?.content);
    if (current != null && values.isEmpty) return current;
    final now = DateTime.now().toIso8601String();
    values['update_time'] = now;
    final int id;
    if (current == null) {
      id = await tx.insert(table, {
        ...original.toMap(),
        'create_time': now,
        ...values,
      });
      if (id <= 0 ||
          (await tx.rawQuery('SELECT changes() AS n')).single['n'] != 1) {
        throw StateError('Note was not inserted');
      }
    } else {
      id = current.id!;
      final changed = await tx.update(
        table,
        values,
        where: 'id = ? AND book_id = ? AND cfi = ?',
        whereArgs: [id, original.bookId, original.cfi],
      );
      if (changed != 1) throw StateError('Note was not updated');
    }
    final saved = BookNote.fromDb(
      (await tx.query(table, where: 'id = ?', whereArgs: [id])).single,
    );
    if (saved.bookId != original.bookId ||
        saved.cfi != original.cfi ||
        values.entries.any((e) => saved.toMap()[e.key] != e.value)) {
      throw StateError('Note changed while saving');
    }
    return saved;
  });

  Future<int> importNew(int bookId, List<BookNote> notes) async =>
      (await database).transaction((tx) async {
        var inserted = 0;
        for (final note in notes) {
          final target = BookNote.fromDb({
            ...note.toMap(),
            'book_id': bookId,
            'id': null,
          });
          if (await _find(tx, target) != null) continue;
          final id = await tx.insert(table, {
            ...target.toMap(),
            'create_time': (note.createTime ?? DateTime.now())
                .toIso8601String(),
          });
          if (id <= 0 ||
              (await tx.rawQuery('SELECT changes() AS n')).single['n'] != 1) {
            throw StateError('Note import failed');
          }
          inserted++;
        }
        return inserted;
      });

  Future<List<BookNote>> selectBookNoteByCfiAndBookId(
    String cfi,
    int bookId,
  ) async {
    return queryList(
      table,
      mapper: BookNote.fromDb,
      where: 'cfi = ? AND book_id = ? AND $_typeFilter',
      whereArgs: [cfi, bookId],
      orderBy: 'update_time ASC',
    );
  }

  Future<List<BookNote>> selectBookNotesByBookId(int bookId) async {
    return queryList(
      table,
      mapper: BookNote.fromDb,
      where: 'book_id = ? AND $_typeFilter',
      whereArgs: [bookId],
      orderBy: 'update_time DESC',
    );
  }

  Future<BookNote> selectBookNoteById(int id) async {
    final note = await querySingle(
      table,
      mapper: BookNote.fromDb,
      where: 'id = ?',
      whereArgs: [id],
    );

    if (note == null) {
      throw StateError('Book note with id $id not found');
    }

    return note;
  }

  Future<List<Map<String, int>>> selectAllBookIdAndNotes() async {
    return rawQueryList(
      'SELECT book_id, COUNT(id) AS number_of_notes FROM $table WHERE $_typeFilter GROUP BY book_id ORDER BY number_of_notes DESC',
      mapper: (row) => <String, int>{
        'bookId': row['book_id'] as int? ?? 0,
        'numberOfNotes': row['number_of_notes'] as int? ?? 0,
      },
    ).then((rows) => rows.where((element) => element['bookId'] != 0).toList());
  }

  Future<Map<String, int>> selectNumberOfNotesAndBooks() async {
    final result = await rawQuerySingle(
      'SELECT COUNT(id) AS number_of_notes, COUNT(DISTINCT book_id) AS number_of_books FROM $table WHERE $_typeFilter',
      mapper: (row) => <String, int>{
        'numberOfNotes': row['number_of_notes'] as int? ?? 0,
        'numberOfBooks': row['number_of_books'] as int? ?? 0,
      },
    );

    return result ?? const {'numberOfNotes': 0, 'numberOfBooks': 0};
  }

  Future<void> deleteBookNoteById(int id, {BookNote? expected}) async {
    final count = await (await database).delete(
      table,
      where: expected == null
          ? 'id = ?'
          : 'id = ? AND book_id = ? AND cfi = ? AND reader_note IS ?',
      whereArgs: [
        id,
        if (expected != null) ...[
          expected.bookId,
          expected.cfi,
          expected.readerNote,
        ],
      ],
    );
    if (count != 1) throw StateError('Note was not deleted');
  }

  Future<List<BookNote>> searchBookNotes(String keyword) {
    final query = keyword.trim();
    if (query.isEmpty) {
      return Future.value(const []);
    }
    return searchBookNotesAdvanced(keyword: query, types: annotationTypes);
  }

  Future<List<BookNote>> searchBookNotesAdvanced({
    String? keyword,
    Set<int>? allowedBooks,
    Set<int>? quoteBooks,
    bool matchChapters = true,
    int? bookId,
    DateTime? from,
    DateTime? to,
    int? limit,
    List<String>? types,
  }) async {
    final where = <String>[];
    final whereArgs = <Object?>[];
    final query = keyword?.trim();

    // Filter by types (defaults to annotation types if not specified)
    final filterTypes = types ?? annotationTypes;
    if (filterTypes.isNotEmpty) {
      where.add("type IN ('${filterTypes.join("', '")}')");
    }

    if (allowedBooks != null) where.add(bookIdFilter(allowedBooks));
    final quoted = bookIdFilter(quoteBooks);
    if (quoteBooks != null) {
      where.add("($quoted OR trim(coalesce(reader_note, '')) <> '')");
    }
    if (query != null && query.isNotEmpty) {
      final pattern = '%$query%';
      final text = matchChapters ? '(content LIKE ? OR chapter LIKE ?)' : 'content LIKE ?';
      where.add('(reader_note LIKE ? OR ($quoted AND $text))');
      whereArgs.addAll([pattern, pattern, if (matchChapters) pattern]);
    }

    if (bookId != null) {
      where.add('book_id = ?');
      whereArgs.add(bookId);
    }

    if (from != null) {
      where.add('update_time >= ?');
      whereArgs.add(from.toIso8601String());
    }

    if (to != null) {
      where.add('update_time <= ?');
      whereArgs.add(to.toIso8601String());
    }

    return queryList(
      table,
      mapper: BookNote.fromDb,
      where: where.isEmpty ? null : where.join(' AND '),
      whereArgs: whereArgs.isEmpty ? null : whereArgs,
      orderBy: 'update_time DESC',
      limit: limit,
    );
  }

  Future<BookNote?> selectRandomNote() async {
    return rawQuerySingle(
      'SELECT * FROM $table WHERE $_typeFilter ORDER BY RANDOM() LIMIT 1',
      mapper: BookNote.fromDb,
    );
  }
}

final bookNoteDao = BookNoteDao();
