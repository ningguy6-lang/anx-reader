import 'package:anx_reader/dao/book.dart';
import 'package:anx_reader/service/ai/book_filter.dart';
import 'package:anx_reader/service/ai/privacy.dart';
import 'package:anx_reader/dao/reading_time.dart';
import 'package:anx_reader/models/book.dart';
import 'package:anx_reader/models/reading_time.dart';
import 'package:anx_reader/utils/date/convert_seconds.dart';

class ReadingHistoryRecord {
  ReadingHistoryRecord({required this.book, required this.entry});

  final Book book;
  final ReadingTime entry;

  Map<String, dynamic> toMap() {
    return {
      'bookId': book.id,
      'bookTitle': book.title,
      'author': book.author,
      'date': entry.date,
      'readingDuration': convertSeconds(entry.readingTime),
      'groupId': book.groupId,
    };
  }
}

class ReadingHistoryRepository {
  const ReadingHistoryRepository(this.privacy);
  final AiPrivacy privacy;

  Future<List<ReadingHistoryRecord>> fetchHistory({
    int? bookId,
    DateTime? from,
    DateTime? to,
    int limit = 20,
  }) async {
    if (!privacy.available(AiData.readingInfo, AiExtra.activity)) {
      throw const AiPrivacyDenied(AiData.readingInfo);
    }
    final filter = AiBookFilter(await readingTimeDao.database, privacy);
    final entries = await readingTimeDao.queryReadingHistory(
      allowedBooks: await filter.ids(AiData.readingInfo),
      bookId: bookId,
      from: from,
      to: to,
      limit: limit,
    );

    if (entries.isEmpty) {
      return const [];
    }

    final bookIds = entries.map((entry) => entry.bookId).toSet().toList();
    final books = await bookDao.selectBooksByIds(bookIds);
    final bookMap = {for (final book in books) book.id: book};

    final records = <ReadingHistoryRecord>[];
    for (final entry in entries) {
      final book = bookMap[entry.bookId];
      if (book == null ||
          !privacy.permits(
            AiData.readingInfo,
            book.privacyKey,
            AiExtra.activity,
          )) {
        continue;
      }
      records.add(ReadingHistoryRecord(book: book, entry: entry));
    }
    return records;
  }
}
