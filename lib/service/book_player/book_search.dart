import 'dart:async';
import 'dart:convert';

import 'package:anx_reader/utils/webView/epub_webview_controller.dart';
import 'package:uuid/uuid.dart';

typedef SearchJson = Map<String, dynamic>;

class BookSearchResult {
  const BookSearchResult(this.results, this.coverage);
  final List<SearchJson> results;
  final SearchJson coverage;
  bool get completed =>
      coverage['visited'] == coverage['total'] &&
      coverage['text'] == coverage['total'] &&
      coverage['total'] > 0 &&
      coverage['truncated'] == false &&
      (coverage['failed'] as List).isEmpty;
  String? get warning {
    final failed = (coverage['failed'] as List).length;
    final empty = (coverage['empty'] as List).length;
    if (completed) return null;
    return [
      '可检索 ${coverage['text']}/${coverage['total']}',
      if (empty > 0) '$empty 页或章节没有文字层',
      if (failed > 0) '$failed 页或章节读取失败',
      if (coverage['truncated'] == true) '已达到结果上限',
    ].join(' · ');
  }
}

/// All three hosts drain the same ordered batches, including the last batch.
/// A progress sample of 1.0 is never a completion signal.
Future<BookSearchResult> searchBookText(
  EpubWebViewController controller,
  String query, {
  bool visible = false,
  int? maxResults,
  int? maxSnippets,
  Duration timeout = const Duration(minutes: 2),
  bool Function()? isCurrent,
  void Function(List<SearchJson>, double)? onBatch,
}) async {
  final id = const Uuid().v4();
  final options = jsonEncode({
    'id': id,
    'visible': visible,
    if (maxResults != null) 'maxResults': maxResults,
    if (maxSnippets != null) 'maxSnippets': maxSnippets,
  });
  final results = <SearchJson>[];
  final watch = Stopwatch()..start();
  void ensureActive() {
    if (isCurrent?.call() == false) throw StateError('Search cancelled');
    if (watch.elapsed >= timeout) throw TimeoutException('Search timed out');
  }

  try {
    ensureActive();
    await controller
        .execute('void window.search(${jsonEncode(query)},$options)')
        .timeout(timeout);
    while (true) {
      ensureActive();
      dynamic raw = await controller
          .evaluate("window.readBookSearch('$id',${results.length})")
          .timeout(timeout - watch.elapsed);
      ensureActive();
      for (var i = 0; i < 2 && raw is String; i++) {
        raw = jsonDecode(raw);
      }
      if (raw is! Map ||
          raw['id'] != id ||
          raw['cursor'] != results.length ||
          raw['error'] == true) {
        throw StateError('Invalid or expired search');
      }
      final batch = [
        for (final item in raw['results'] as List)
          Map<String, dynamic>.from(item as Map),
      ];
      results.addAll(batch);
      final progress = (raw['progress'] as num).toDouble();
      onBatch?.call(batch, progress);
      if (raw['done'] == true) {
        final coverage = Map<String, dynamic>.from(raw['coverage'] as Map);
        final hits = results.fold<int>(
          0,
          (sum, item) => sum + (item['subitems'] as List).length,
        );
        if (coverage['hits'] != hits) {
          throw StateError('Search results incomplete');
        }
        return BookSearchResult(results, coverage);
      }
      if (batch.isEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 90));
      }
    }
  } finally {
    try {
      await controller
          .execute("void window.releaseBookSearch('$id')")
          .timeout(const Duration(seconds: 1));
    } catch (_) {
      // The document may have closed while a page was being searched.
    }
  }
}
