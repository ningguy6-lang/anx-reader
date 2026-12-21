import 'dart:async';

import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/providers/current_reading.dart';
import 'package:anx_reader/service/ai/privacy.dart';
import 'package:anx_reader/service/ai/tools/ai_tool_registry.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'base_tool.dart';

class CurrentReadingMetadataTool
    extends RepositoryTool<JsonMap, Map<String, dynamic>> {
  CurrentReadingMetadataTool(this._ref, this._privacy)
    : super(
        name: 'current_reading_metadata',
        description: 'Fetch up-to-date metadata about the active reading session. Use when you need book identifiers, progress, chapter details, or to confirm whether the user is currently reading. Returns flags for reading state plus book, progress, and chapter objects when available.',
        inputJsonSchema: const {
          'type': 'object',
          'properties': <String, dynamic>{},
        },
        timeout: const Duration(seconds: 2),
      );

  final WidgetRef _ref;
  final AiPrivacy _privacy;

  @override
  JsonMap parseInput(Map<String, dynamic> json) {
    return json;
  }

  @override
  Future<Map<String, dynamic>> run(JsonMap input) async {
    final state = _ref.read(currentReadingProvider);
    final book = state.book;
    _privacy.require(
      AiData.readingInfo,
      bookKey: book?.privacyKey,
      extra: AiExtra.activity,
    );
    final text = _privacy.permits(
      AiData.bookText,
      book?.privacyKey,
      AiExtra.chapters,
    );

    if (!state.isReading || book == null) {
      return {
        'isReading': false,
        'message': 'No active reading session is detected. The user might not be reading right now.',
      };
    }

    return {
      'isReading': true,
      'book': {
        'id': book.id,
        'title': book.title,
        'author': book.author,
        'groupId': book.groupId,
        'rating': book.rating,
        if (text) 'description': book.description,
        if (text) 'lastReadPosition': book.lastReadPosition,
        'readingPercentage': book.readingPercentage,
        'createTime': book.createTime.toIso8601String(),
        'updateTime': book.updateTime.toIso8601String(),
      },
      'progress': {'percentage': state.percentage, if (text) 'cfi': state.cfi},
      'chapter': {
        if (text) 'title': state.chapterTitle,
        if (text) 'href': state.chapterHref,
        'currentPage': state.chapterCurrentPage,
        'totalPages': state.chapterTotalPages,
      },
    };
  }
}

final AiToolDefinition currentReadingMetadataToolDefinition = AiToolDefinition(
  id: 'current_reading_metadata',
  displayNameBuilder: (L10n l10n) => l10n.aiToolCurrentReadingMetadataName,
  descriptionBuilder: (L10n l10n) =>
      l10n.aiToolCurrentReadingMetadataDescription,
  build: (context) =>
      CurrentReadingMetadataTool(context.ref, context.privacy).tool,
);
