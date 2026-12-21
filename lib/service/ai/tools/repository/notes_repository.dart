import 'package:anx_reader/dao/book.dart';
import 'package:anx_reader/dao/book_note.dart';
import 'package:anx_reader/models/book.dart';
import 'package:anx_reader/models/book_note.dart';
import 'package:anx_reader/service/ai/privacy.dart';
import 'package:anx_reader/service/ai/book_filter.dart';

class NoteSearchResult {
  NoteSearchResult({required this.book, required this.note});

  final Book book;
  final BookNote note;

  Map<String, dynamic> toMap(AiPrivacy privacy) {
    final key = book.privacyKey;
    privacy.require(AiData.notes, bookKey: key);
    final quoted =
        privacy.permits(AiData.notes, key, AiExtra.quotes) &&
        privacy.permits(AiData.bookText, key);
    final activity = privacy.permits(AiData.readingInfo, key, AiExtra.activity);
    return {
      'readerNote': note.readerNote,
      if (quoted) 'content': note.content,
      if (privacy.permits(AiData.readingInfo, key)) ...{
        'bookId': book.id,
        'bookTitle': book.title,
        'author': book.author,
        'noteId': note.id,
        if (activity &&
            quoted &&
            privacy.available(AiData.bookText, AiExtra.chapters)) ...{
          'chapter': note.chapter,
          'cfi': note.cfi,
        },
        if (activity) 'updatedAt': note.updateTime.toIso8601String(),
      },
    };
  }
}

class NotesRepository {
  const NotesRepository(this.privacy);
  final AiPrivacy privacy;

  Future<List<NoteSearchResult>> searchNotes({
    String? keyword,
    int? bookId,
    DateTime? from,
    DateTime? to,
    int limit = 10,
  }) async {
    if (!privacy.available(AiData.notes)) {
      throw const AiPrivacyDenied(AiData.notes);
    }
    final dates = from != null || to != null;
    final metadata = bookId != null || dates;
    if (metadata &&
        !privacy.available(
          AiData.readingInfo,
          dates ? AiExtra.activity : null,
        )) {
      throw const AiPrivacyDenied(AiData.readingInfo);
    }
    final filter = AiBookFilter(await bookNoteDao.database, privacy);
    var ids = await filter.ids(AiData.notes);
    if (metadata) {
      final info = await filter.ids(AiData.readingInfo);
      if (info != null) ids = ids?.intersection(info) ?? info;
    }
    final quoteIds =
        privacy.available(AiData.notes, AiExtra.quotes) &&
            privacy.available(AiData.bookText)
        ? await filter.ids(AiData.bookText)
        : <int>{};
    final notes = await bookNoteDao.searchBookNotesAdvanced(
      keyword: keyword?.trim(),
      allowedBooks: ids,
      quoteBooks: quoteIds,
      matchChapters:
          privacy.available(AiData.bookText, AiExtra.chapters) &&
          privacy.available(AiData.readingInfo, AiExtra.activity) &&
          !privacy.rule(AiData.readingInfo).filtered,
      bookId: bookId,
      from: from,
      to: to,
      limit: limit,
    );

    if (notes.isEmpty) {
      return const [];
    }

    final bookIds = notes.map((note) => note.bookId).toSet().toList();
    final books = await bookDao.selectBooksByIds(bookIds);
    final bookMap = {for (final book in books) book.id: book};

    final results = <NoteSearchResult>[];
    for (final note in notes) {
      final book = bookMap[note.bookId];
      if (book == null || !privacy.permits(AiData.notes, book.privacyKey)) {
        continue;
      }
      results.add(NoteSearchResult(book: book, note: note));
      if (results.length >= limit) {
        break;
      }
    }

    return results;
  }
}
