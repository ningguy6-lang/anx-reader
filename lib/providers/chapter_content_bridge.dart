import 'package:anx_reader/service/reading/reading_session.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

typedef CurrentChapterContentFetcher = Future<String> Function({
  int? maxCharacters,
});
typedef ChapterContentByHrefFetcher = Future<String> Function(
  String href, {
  int? maxCharacters,
});

class ChapterContentHandlers {
  const ChapterContentHandlers({
    this.source,
    required this.fetchCurrentChapter,
    required this.fetchChapterByHref,
  });

  final SourceReader? source;
  final CurrentChapterContentFetcher fetchCurrentChapter;
  final ChapterContentByHrefFetcher fetchChapterByHref;
}

class ChapterContentBridge extends Notifier<ChapterContentHandlers?> {
  @override
  ChapterContentHandlers? build() => null;
  void attach(ChapterContentHandlers? handlers) => state = handlers;
}

final chapterContentBridgeProvider =
    NotifierProvider<ChapterContentBridge, ChapterContentHandlers?>(
      ChapterContentBridge.new,
    );
