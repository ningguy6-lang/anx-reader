import 'dart:async';
import 'dart:convert';

import 'package:anx_reader/providers/toc_search.dart';
import 'package:anx_reader/service/book_player/book_search.dart';
import 'package:anx_reader/utils/webView/epub_webview_controller.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _Reader extends Fake implements EpubWebViewController {
  _Reader({this.limit = false, this.delayed = false});
  final bool limit, delayed;
  late Map options;
  int polls = 0, disposed = 0;
  final gate = Completer<void>();
  @override
  Future<void> execute(String source) async {
    if (source.contains('releaseBookSearch')) {
      disposed++;
      return;
    }
    final args = jsonDecode(
      '[${source.substring(source.indexOf('(') + 1, source.length - 1)}]',
    ) as List;
    expect(args.first, "reader's query");
    options = args.last;
  }

  @override
  Future<dynamic> evaluate(String source) async {
    polls++;
    if (delayed) await gate.future;
    final done = polls > 1;
    return jsonEncode(
      jsonEncode({
        'id': options['id'],
        'cursor': 0,
        'progress': 1.0,
        'done': done,
        'results': [
          if (done)
            {
              'index': 3,
              'label': 'final',
              'cfi': 'last',
              'subitems': [
                {
                  'cfi': 'last',
                  'excerpt': {'pre': '', 'match': 'end', 'post': ''},
                },
              ],
            },
        ],
        if (done)
          'coverage': {
            'total': 4,
            'visited': 4,
            'text': 4,
            'failed': [],
            'empty': [],
            'truncated': limit,
            'hits': 1,
          },
      }),
    );
  }
}

void main() {
  for (final visible in [true, false]) {
    for (final truncated in [false, true]) {
      test(
        'visible=$visible, truncated=$truncated: poll beyond progress 100 until atomic final batch',
        () async {
          final reader = _Reader(limit: truncated);
          final container = ProviderContainer();
          addTearDown(container.dispose);
          final toc = container.read(tocSearchProvider.notifier);
          toc.start("reader's query");
          final response = await searchBookText(
            reader,
            "reader's query",
            visible: visible,
            maxResults: 1,
            maxSnippets: 1,
            onBatch: (batch, progress) {
              expect(container.read(tocSearchProvider).isSearching, true);
              toc.append(batch, progress);
            },
          );
          toc.finish(response.warning);
          expect(reader.options['visible'], visible);
          expect(reader.polls, 2);
          expect(response.completed, !truncated);
          expect(
            container
                .read(tocSearchProvider)
                .results
                .single
                .subitems
                .single
                .cfi,
            'last',
          );
          expect(container.read(tocSearchProvider).isSearching, false);
          expect(reader.disposed, 1);
        },
      );
    }
  }
  test(
    'cleared or replaced search ignores a pending native response',
    () async {
      final reader = _Reader(delayed: true);
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final toc = container.read(tocSearchProvider.notifier);
      final id = toc.start('first');
      final pending = searchBookText(
        reader,
        "reader's query",
        isCurrent: () => toc.isCurrent(id),
        onBatch: (_, _) => fail('stale result'),
      );
      await Future<void>.delayed(Duration.zero);
      toc.clear();
      toc.start('new');
      reader.gate.complete();
      await expectLater(pending, throwsStateError);
      expect(reader.disposed, 1);
      expect(container.read(tocSearchProvider).query, 'new');
      expect(container.read(tocSearchProvider).results, isEmpty);
    },
  );
}
