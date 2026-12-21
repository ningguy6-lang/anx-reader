import 'dart:async';
import 'dart:io';

import 'package:anx_reader/models/book.dart';
import 'package:anx_reader/service/ai/privacy.dart';
import 'package:anx_reader/service/book_player/book_search.dart';
import 'package:anx_reader/page/home_page.dart';
import 'package:anx_reader/page/reader_handle.dart';
import 'package:anx_reader/providers/current_reading.dart';
import 'package:anx_reader/service/ai/tools/input/book_content_search_input.dart';
import 'package:anx_reader/service/ai/tools/repository/books_repository.dart'
    show BooksRepository;
import 'package:anx_reader/service/book_player/book_player_server.dart';
import 'package:anx_reader/utils/webView/generate_url.dart';
import 'package:anx_reader/utils/webView/anx_headless_webview.dart';
import 'package:anx_reader/utils/webView/epub_webview_controller.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

class BookContentSearchRepository {
  BookContentSearchRepository({
    required this.ref,
    required BooksRepository booksRepository,
    this.cancelled,
    Duration? searchTimeout,
  }) : _booksRepository = booksRepository,
       _searchTimeout = searchTimeout ?? const Duration(minutes: 2);

  final WidgetRef ref;
  final bool Function()? cancelled;
  final BooksRepository _booksRepository;
  final Duration _searchTimeout;

  Future<Map<String, dynamic>> search(BookContentSearchInput input) async {
    final handle =
        ReaderScope.of(ref.context) ?? ref.read(readerRoutesProvider).current;
    final valid = handle?.capture();
    final keyword = input.keyword.trim();
    if (keyword.isEmpty) throw ArgumentError('keyword must not be empty');
    final watch = Stopwatch()..start();
    final book = await _resolveBook(input.bookId);
    _booksRepository.privacy.require(
      AiData.bookText,
      bookKey: book.privacyKey,
      extra: AiExtra.chapters,
    );
    final maxResults = input.resolvedMaxResults(),
        maxSnippets = input.resolvedMaxSnippets();
    final maxCharacters = input.resolvedMaxCharacters();
    bool active() => cancelled?.call() != true && ref.context.mounted;
    if (!active()) throw StateError('Search cancelled');
    Future<BookSearchResult> run(
      EpubWebViewController controller,
      bool Function() current,
    ) => searchBookText(
      controller,
      keyword,
      maxResults: maxResults,
      maxSnippets: maxSnippets,
      timeout: _searchTimeout,
      isCurrent: () => active() && current(),
    );
    final BookSearchResult response;
    if (Platform.isWindows) {
      final player = handle?.player;
      bool current() =>
          player != null &&
          player.mounted &&
          valid?.call() == true &&
          identical(player, handle?.player) &&
          ref.read(currentReadingProvider).book?.id == book.id &&
          player.widget.book.privacyKey == book.privacyKey;
      if (player == null || !current()) {
        throw StateError('请先在 Windows 阅读器中打开所选书籍。');
      }
      response = await run(player.webViewController, current);
    } else {
      response = await _headless(book, active, run);
    }
    if (!active()) throw StateError('Search cancelled');
    final results = [
      for (final result in response.results)
        _SearchResult.fromJson(
          result,
          maxSnippets: maxSnippets,
          maxCharacters: maxCharacters,
        ).toMap(),
    ];
    return {
      'bookId': book.id,
      'bookTitle': book.title,
      'keyword': keyword,
      'results': results,
      'searchDurationMs': watch.elapsedMilliseconds,
      'completed': response.completed,
      'coverage': response.coverage,
      if (response.warning != null) 'warning': response.warning,
    };
  }

  // A hidden view can suspend callbacks and animation frames. Open just the
  // book and TOC, then poll the same durable result queue as the live view.
  Future<BookSearchResult> _headless(
    Book book,
    bool Function() active,
    Future<BookSearchResult> Function(EpubWebViewController, bool Function())
    run,
  ) async {
    final path = Server().readers.add(File(book.fileFullPath));
    final url = generateUrl(
      'http://127.0.0.1:${Server().port}/book/$path',
      '',
      bookId: book.id,
      importing: false,
    );
    final loaded = Completer<EpubWebViewController?>();
    void failed() {
      if (!loaded.isCompleted) loaded.complete(null);
    }

    final view = AnxHeadlessWebView(
      webViewEnvironment: webViewEnvironment,
      initialUrl: '$url&searchOnly=1',
      initialSettings: InAppWebViewSettings(supportZoom: false),
      onLoadStop: (controller, _) {
        if (!loaded.isCompleted) loaded.complete(controller);
      },
      onLoadError: (_, _, _, _) => failed(),
      onLoadHttpError: (_, _, _, _) => failed(),
    );
    const startTimeout = Duration(seconds: 20);
    try {
      await view.run().timeout(startTimeout);
      final controller = await loaded.future.timeout(startTimeout);
      if (controller == null) throw StateError('Reader failed to load');
      final clock = Stopwatch()..start();
      while (active()) {
        final state = await controller
            .evaluate(
              'window.bookSearchFailed ? -1 : window.bookSearchReady ? 1 : 0',
            )
            .timeout(startTimeout);
        if (state.toString() == '1') return await run(controller, active);
        if (state.toString() == '-1') throw StateError('Book failed to load');
        if (clock.elapsed >= startTimeout) {
          throw TimeoutException('Reader did not initialize');
        }
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      throw StateError('Search cancelled');
    } finally {
      Server().readers.remove(path);
      await view.dispose();
    }
  }

  Future<Book> _resolveBook(int bookId) async {
    if (bookId <= 0) {
      throw ArgumentError('bookId must be greater than zero');
    }

    final books = await _booksRepository.fetchByIds([bookId]);
    final book = books[bookId];
    if (book == null) {
      throw StateError('Book with id=$bookId not found.');
    }
    if (book.isDeleted) {
      throw StateError('Book with id=$bookId has been deleted.');
    }
    return book;
  }
}

class _SearchResult {
  _SearchResult({
    required this.chapterTitle,
    required this.chapterCfi,
    required this.matches,
  });

  final String chapterTitle;
  final String chapterCfi;
  final List<_SearchMatch> matches;

  Map<String, dynamic> toMap() {
    return {
      'chapterTitle': chapterTitle,
      'chapterCfi': chapterCfi,
      'matches': matches.map((match) => match.toMap()).toList(),
    };
  }

  static _SearchResult fromJson(
    Map<String, dynamic> json, {
    required int maxSnippets,
    required int? maxCharacters,
  }) {
    final label = (json['label'] as String?)?.trim() ?? '';
    final cfi = (json['cfi'] as String?)?.trim() ?? '';
    final rawSubitems = (json['subitems'] as List?) ?? const [];

    final matches = <_SearchMatch>[];
    for (final entry in rawSubitems.take(maxSnippets)) {
      if (entry is Map<String, dynamic>) {
        matches.add(_SearchMatch.fromJson(entry, maxCharacters: maxCharacters));
      } else if (entry is Map) {
        matches.add(
          _SearchMatch.fromJson(
            Map<String, dynamic>.from(entry),
            maxCharacters: maxCharacters,
          ),
        );
      }
    }

    return _SearchResult(
      chapterTitle: label,
      chapterCfi: cfi,
      matches: matches,
    );
  }
}

class _SearchMatch {
  _SearchMatch({
    required this.cfi,
    required this.pre,
    required this.match,
    required this.post,
  });

  final String cfi;
  final String pre;
  final String match;
  final String post;

  Map<String, dynamic> toMap() {
    return {'cfi': cfi, 'pre': pre, 'match': match, 'post': post};
  }

  static _SearchMatch fromJson(
    Map<String, dynamic> json, {
    required int? maxCharacters,
  }) {
    final cfi = (json['cfi'] as String?)?.trim() ?? '';
    final excerpt = (json['excerpt'] as Map?) ?? const {};
    final pre = _sanitizeSnippet(excerpt['pre'], maxCharacters);
    final match = _sanitizeSnippet(excerpt['match'], maxCharacters);
    final post = _sanitizeSnippet(excerpt['post'], maxCharacters);

    return _SearchMatch(cfi: cfi, pre: pre, match: match, post: post);
  }

  static String _sanitizeSnippet(dynamic value, int? maxCharacters) {
    final content = (value is String ? value : value?.toString() ?? '').trim();
    if (maxCharacters == null || content.length <= maxCharacters) {
      return content;
    }
    return content.substring(0, maxCharacters);
  }
}
