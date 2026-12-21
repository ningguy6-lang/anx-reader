import 'package:anx_reader/dao/book.dart';
import 'package:anx_reader/models/book.dart';
import 'package:anx_reader/service/ai/privacy.dart';

class BookSearchResult {
  BookSearchResult(this.book);

  final Book book;

  Map<String, dynamic> toMap(AiPrivacy privacy) {
    final key = book.privacyKey;
    privacy.require(AiData.readingInfo, bookKey: key);
    final activity = privacy.permits(AiData.readingInfo, key, AiExtra.activity);
    return {
      'bookId': book.id,
      'title': book.title,
      'author': book.author,
      if (activity) 'readingPercentage': book.readingPercentage,
      if (privacy.permits(AiData.bookText, key, AiExtra.chapters)) ...{
        'description': book.description,
        if (activity) 'lastReadPosition': book.lastReadPosition,
      },
      'groupId': book.groupId,
      if (activity) 'updatedAt': book.updateTime.toIso8601String(),
      'isDeleted': book.isDeleted,
    };
  }
}

class BooksRepository {
  const BooksRepository(this.privacy);
  final AiPrivacy privacy;
  bool _allowed(Book book) =>
      privacy.permits(AiData.readingInfo, book.privacyKey);

  Future<Map<int, Book>> fetchByIds(Iterable<int> ids) async {
    final uniqueIds = ids.where((id) => id > 0).toSet().toList();
    if (uniqueIds.isEmpty) {
      return const <int, Book>{};
    }

    final books = await bookDao.selectBooksByIds(uniqueIds);
    return {for (final book in books.where(_allowed)) book.id: book};
  }

  Future<List<BookSearchResult>> searchBooks({
    String? keyword,
    int? groupId,
    bool includeDeleted = false,
    int limit = 10,
  }) async {
    final query = keyword?.trim() ?? '';

    List<Book> books;
    if (query.isEmpty) {
      books = await bookDao.selectBooks();
    } else {
      books = await bookDao.searchBooks(query);
    }

    if (!includeDeleted) {
      books = books.where((book) => !book.isDeleted).toList();
    }

    if (groupId != null) {
      books = books.where((book) => book.groupId == groupId).toList();
    }

    final visible = books.where(_allowed).toList();
    // The shelf normally sorts by the last update. Do not reveal recency
    // through ordering or the first page when activity is disabled.
    if (!privacy.available(AiData.readingInfo, AiExtra.activity)) {
      visible.sort((a, b) => a.title.compareTo(b.title));
    }
    return visible.take(limit).map(BookSearchResult.new).toList();
  }
}
