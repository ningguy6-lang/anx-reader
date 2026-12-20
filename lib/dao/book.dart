import 'package:anx_reader/dao/base_dao.dart';
import 'package:anx_reader/models/book.dart';

/// A reading page owns a position, never a snapshot of the entire book.
/// Queue writes in gesture order. A remote relocation wins over an in-flight
/// write. Only a subsequent distinct turn can change that position again.
class ReaderProgress {
  ReaderProgress(this.dao, Book book)
    : id = book.id,
      path = book.filePath,
      _expected = book.lastReadPosition,
      _percent = book.readingPercentage,
      _last = book.lastReadPosition;
  final BookDao dao;
  final int id;
  final String path;
  String _expected, _last;
  double _percent;
  Future<void> _tail = Future.value();
  int _generation = 0;

  /// Await the last queued turn before taking the end-of-reading snapshot.
  Future<void> get settled => _tail;

  Future<bool> save(String position, double percentage) {
    if (position.isEmpty || position == _last) return Future.value(false);
    _last = position;
    final generation = ++_generation;
    final operation = _tail.then((_) async {
      if (generation != _generation) return false;
      final db = await dao.database;
      final saved = await db.transaction((tx) async {
        final changed = await tx.update(
          'tb_books',
          {
            'last_read_position': position,
            'reading_percentage': percentage,
            'update_time': DateTime.now().toIso8601String(),
          },
          where: "id = ? AND file_path = ? AND is_deleted = 0 AND coalesce(last_read_position,'') = ? AND coalesce(reading_percentage,0) = ?",
          whereArgs: [id, path, _expected, _percent],
        );
        if (changed == 1) return true;
        final current = await tx.query(
          'tb_books',
          columns: ['last_read_position', 'reading_percentage'],
          where: 'id = ? AND file_path = ? AND is_deleted = 0',
          whereArgs: [id, path],
        );
        if (current.isNotEmpty) {
          _expected = current.single['last_read_position'] as String? ?? '';
          _percent =
              (current.single['reading_percentage'] as num?)?.toDouble() ?? 0;
        }
        ++_generation;
        return false;
      });
      if (saved) {
        _expected = position;
        _percent = percentage;
      }
      return saved;
    });
    _tail = operation.then<void>(
      (_) {},
      onError: (Object _) {
        if (generation == _generation) _last = _expected;
      },
    );
    return operation;
  }
}

class BookDao extends BaseDao {
  BookDao();

  static const String table = 'tb_books';

  Future<int> save(Book book) async {
    if (book.id != -1) {
      await updateBook(book);
      return book.id;
    }
    return insert(table, book.toMap());
  }

  Future<int> insertBook(Book book) => save(book);

  Future<void> editDetails(
    Book original, {
    String? title,
    String? author,
    double? rating,
  }) async {
    final fields = <String, Object>{
      if (title != null) 'title': title,
      if (author != null) 'author': author,
      if (rating != null) 'rating': rating,
    };
    if (fields.isEmpty) return;
    final count = await update(
      table,
      fields,
      where:
          'id = ? AND file_path = ? AND is_deleted = 0'
          '${rating != null ? " AND COALESCE(rating,0) = ?" : ""}'
          '${title != null ? " AND COALESCE(title,'') = ?" : ""}'
          '${author != null ? " AND COALESCE(author,'') = ?" : ""}',
      whereArgs: [
        original.id,
        original.filePath,
        if (rating != null) original.rating,
        if (title != null) original.title,
        if (author != null) original.author,
      ],
    );
    if (count != 1) throw StateError('Book changed while editing');
  }

  Future<void> updateBook(Book book) async {
    book.updateTime = DateTime.now();
    // A reader or search result may predate a folder move or cover change.
    // Only dedicated operations may replace either field after insertion.
    await update(
      table,
      book.toMap()
        ..remove('group_id')
        ..remove('cover_path'),
      where: 'id = ?',
      whereArgs: [book.id],
    );
  }

  Future<List<Book>> selectBooks({bool includeDeleted = true}) {
    return queryList(
      table,
      mapper: Book.fromDb,
      where: includeDeleted ? null : 'is_deleted = 0',
      orderBy: 'update_time DESC',
    );
  }

  Future<List<Book>> selectNotDeleteBooks() {
    return selectBooks(includeDeleted: false);
  }

  Future<Book> selectBookById(int id) async {
    final book = await querySingle(
      table,
      mapper: Book.fromDb,
      where: 'id = ?',
      whereArgs: [id],
    );

    if (book == null) {
      throw StateError('Book with id $id not found');
    }
    return book;
  }

  Future<List<String>> getCurrentBooks() async {
    final books = await selectNotDeleteBooks();
    return books.map((book) => book.filePath).toList(growable: false);
  }

  Future<List<String>> getCurrentCover() async {
    final books = await selectNotDeleteBooks();
    return books.map((book) => book.coverPath).toList(growable: false);
  }

  Future<List<Book>> selectAllBooks() {
    return selectBooks();
  }

  Future<Book?> getBookByMd5(String md5) {
    return querySingle(
      table,
      mapper: Book.fromDb,
      where: 'file_md5 = ?',
      whereArgs: [md5],
    );
  }

  Future<List<Book>> searchBooks(String keyword) async {
    final query = keyword.trim();
    if (query.isEmpty) {
      return const [];
    }

    return queryList(
      table,
      mapper: Book.fromDb,
      where: 'is_deleted = 0 AND (title LIKE ? OR author LIKE ?)',
      whereArgs: ['%$query%', '%$query%'],
      orderBy: 'update_time DESC',
    );
  }

  Future<List<Book>> selectBooksByIds(List<int> ids) async {
    if (ids.isEmpty) {
      return const [];
    }

    final placeholders = List.filled(ids.length, '?').join(',');
    return rawQueryList(
      'SELECT * FROM $table WHERE is_deleted = 0 AND id IN ($placeholders)',
      arguments: ids,
      mapper: Book.fromDb,
    );
  }

  Future<void> updateBookMd5(int bookId, String md5) {
    return update(
      table,
      {'file_md5': md5, 'update_time': DateTime.now().toIso8601String()},
      where: 'id = ?',
      whereArgs: [bookId],
    );
  }

  Future<List<Book>> getBooksWithoutMd5() {
    return queryList(
      table,
      mapper: Book.fromDb,
      where: "is_deleted = 0 AND (file_md5 IS NULL OR file_md5 = '')",
      orderBy: 'update_time DESC',
    );
  }
}

final bookDao = BookDao();
