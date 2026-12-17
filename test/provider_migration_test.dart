import 'package:anx_reader/providers/book_filters.dart';
import 'package:anx_reader/providers/chapter_content_bridge.dart';
import 'package:anx_reader/providers/search.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'reading filter toggles and search state is scoped to its container',
    () {
      final scope = ProviderContainer.test();
      final second = ProviderContainer.test();
      final filter = scope.read(readingStatusFilterProvider.notifier);
      filter.toggle(ReadingStatusFilter.reading);
      expect(
        scope.read(readingStatusFilterProvider),
        ReadingStatusFilter.reading,
      );
      filter.toggle(ReadingStatusFilter.reading);
      expect(scope.read(readingStatusFilterProvider), ReadingStatusFilter.none);
      scope.read(searchQueryProvider.notifier).setQuery('月亮');
      expect(scope.read(searchQueryProvider), '月亮');
      expect(second.read(searchQueryProvider), isEmpty);
    },
  );

  test('chapter bridge can be detached when the reader closes', () async {
    final scope = ProviderContainer.test();
    final bridge = scope.read(chapterContentBridgeProvider.notifier);
    bridge.attach(
      ChapterContentHandlers(
        fetchCurrentChapter: ({maxCharacters}) async => '第一章',
        fetchChapterByHref: (href, {maxCharacters}) async => href,
      ),
    );
    expect(
      await scope.read(chapterContentBridgeProvider)!.fetchCurrentChapter(),
      '第一章',
    );
    bridge.attach(null);
    expect(scope.read(chapterContentBridgeProvider), isNull);
  });
}
