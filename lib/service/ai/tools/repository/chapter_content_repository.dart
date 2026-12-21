import 'package:anx_reader/providers/chapter_content_bridge.dart';
import 'package:anx_reader/providers/current_reading.dart';
import 'package:anx_reader/service/ai/privacy.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

class ChapterContentRepository {
  const ChapterContentRepository(this.privacy);
  final AiPrivacy privacy;

  static const int _minLimit = 500;
  static const int _maxLimit = 12000;

  int? _resolveLimit(int? value) {
    if (value == null) {
      return null;
    }
    if (value <= 0) {
      return null;
    }
    return value.clamp(_minLimit, _maxLimit);
  }

  Future<Map<String, dynamic>> material(
    WidgetRef ref, {
    String? href,
    int? maxCharacters,
  }) async {
    if (!ref.read(currentReadingProvider).isReading) {
      throw StateError('No active reading session.');
    }
    final bridge = ref.read(chapterContentBridgeProvider);
    final key = bridge?.bookKey;
    privacy.require(AiData.bookText, bookKey: key, extra: AiExtra.chapters);
    privacy.require(AiData.readingInfo, bookKey: key, extra: AiExtra.activity);
    if (key != null &&
        ref.read(currentReadingProvider).book?.privacyKey != key) {
      throw StateError('Reader changed');
    }
    final source = bridge?.source;
    final limit = _resolveLimit(maxCharacters) ?? _maxLimit;
    if (source == null) {
      final text = href == null
          ? await fetchCurrent(ref, maxCharacters: limit)
          : await fetchByHref(ref, href: href, maxCharacters: limit);
      return {'content': text, 'reason': 'unverified', 'complete': false};
    }
    if (href != null && href.trim().isEmpty) {
      throw ArgumentError('href must not be empty');
    }
    final range = await source.read(href: href?.trim(), limit: limit);
    return {
      'content': range.text,
      ...range.toJson(includeText: false),
      'complete':
          range.readable &&
          range.reason == null &&
          range.start == 0 &&
          range.end == range.total,
    };
  }

  Future<String> fetchCurrent(WidgetRef ref, {int? maxCharacters}) async {
    final readingState = ref.read(currentReadingProvider);
    if (!readingState.isReading) {
      throw StateError('No active reading session.');
    }

    final handlers = ref.read(chapterContentBridgeProvider);
    if (handlers == null) {
      throw StateError('Reader bridge is not available.');
    }

    final limit = _resolveLimit(maxCharacters);
    final content = await handlers.fetchCurrentChapter(maxCharacters: limit);
    return _sanitizeContent(content, limit);
  }

  Future<String> fetchByHref(
    WidgetRef ref, {
    required String href,
    int? maxCharacters,
  }) async {
    final normalizedHref = href.trim();
    if (normalizedHref.isEmpty) {
      throw ArgumentError('href must not be empty');
    }

    final readingState = ref.read(currentReadingProvider);
    if (!readingState.isReading) {
      throw StateError('No active reading session.');
    }

    final handlers = ref.read(chapterContentBridgeProvider);
    if (handlers == null) {
      throw StateError('Reader bridge is not available.');
    }

    final limit = _resolveLimit(maxCharacters);
    final content = await handlers.fetchChapterByHref(
      normalizedHref,
      maxCharacters: limit,
    );
    return _sanitizeContent(content, limit);
  }

  String _sanitizeContent(String content, int? limit) {
    final trimmed = content.trim();
    if (limit == null || trimmed.length <= limit) {
      return trimmed;
    }
    return trimmed.substring(0, limit);
  }
}
