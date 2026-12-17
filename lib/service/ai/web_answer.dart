import 'dart:convert';

import 'package:langchain_core/chat_models.dart';

Uri? webLink(Object? value) {
  if (value is! String || value.contains(RegExp(r'[\s\\\x00-\x1f]'))) {
    return null;
  }
  final uri = Uri.tryParse(value);
  if (uri == null ||
      !{'http', 'https'}.contains(uri.scheme) ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty) {
    return null;
  }
  return uri;
}

typedef WebSource = ({Uri url, String title});

class WebChatMessage extends AIChatMessage {
  WebChatMessage(this.answer) : super(content: answer.markdown);
  final WebAnswer answer;

  // Preserve the inert renderer across history reloads. Never serialize raw
  // search widgets, tool calls, hidden reasoning, or provider response bodies.
  @override
  Map<String, dynamic> toMap() => {
    ...super.toMap(),
    'webSources': [
      for (final source in answer.sources)
        {'title': source.title, 'url': source.url.toString()},
    ],
  };

  factory WebChatMessage.fromHistory(Map<String, dynamic> data) {
    final markdown = data['content'] as String;
    final links = <WebSource>[
      for (final s in (data['webSources'] as List).whereType<Map>())
        if (webLink(s['url']) case final Uri url)
          (url: url, title: s['title']?.toString() ?? url.host),
    ];
    return WebChatMessage(
      WebAnswer._(markdown, markdown, List.unmodifiable(links), null),
    );
  }
}

class WebAnswer {
  const WebAnswer._(this.text, this.markdown, this.sources, this.suggestions);

  /// Keep original text separate from links for copying and structured output.
  final String text;
  final String markdown;
  final List<WebSource> sources;
  final String? suggestions;

  static WebAnswer parse(Map data, {bool allowGoogleSuggestions = false}) {
    if (data['error'] != null ||
        data['status'] == 'incomplete' ||
        data['status'] == 'failed' ||
        data['stop_reason'] == 'pause_turn' ||
        data['stop_reason'] == 'max_tokens') {
      throw const FormatException();
    }
    final raw = StringBuffer();
    final formatted = StringBuffer();
    final sources = <Uri, WebSource>{};
    String? suggestions;
    Iterable<Map> items(dynamic v) => v is List ? v.whereType<Map>() : const [];
    String cite(Map link) {
      final uri = webLink(link['url'] ?? link['uri']);
      if (uri == null) return '';
      final title = link['title']?.toString().trim() ?? '';
      sources.putIfAbsent(
        uri,
        () => (url: uri, title: title.isEmpty ? uri.host : title),
      );
      final target = uri
          .toString()
          .replaceAll('(', '%28')
          .replaceAll(')', '%29');
      return ' [【${sources.keys.toList().indexOf(uri) + 1}】]($target)';
    }

    void block(dynamic content, dynamic annotations) {
      if (content is! String || content.isEmpty) return;
      raw.write(content);
      final chars = content.runes.toList();
      final links = <int, Set<String>>{};
      for (final annotation in items(annotations)) {
        final nested = annotation['url_citation'];
        final link = nested is Map ? nested : annotation;
        final marker = cite(link);
        if (marker.isEmpty) continue;
        final end = link['end_index'] ?? annotation['end_index'];
        final offset = end is int && end >= 0 && end <= chars.length
            ? end
            : chars.length;
        links.putIfAbsent(offset, () => {}).add(marker);
      }
      int start = 0;
      for (final end in links.keys.toList()..sort()) {
        formatted.write(String.fromCharCodes(chars, start, end));
        formatted.write(links[end]!.join());
        start = end;
      }
      formatted.write(String.fromCharCodes(chars, start));
    }

    if (data['choices'] is List) {
      final choice = items(data['choices']).first;
      if (const {
        'length',
        'content_filter',
        'tool_calls',
      }.contains(choice['finish_reason'])) {
        throw const FormatException();
      }
      final message = choice['message'] as Map;
      // A successful HTTP request may still contain only failed search calls.
      // Some steps are optional, so a later successful search remains usable.
      final calls = items(message['server_tool_calls'])
          .expand((step) => items(step['calls']))
          .where(
            (call) =>
                call['type'] == 'deepseek_web_search' &&
                call['kind'] == 'search',
          );
      if (calls.isNotEmpty && calls.every((c) => c['status'] == 'failed')) {
        throw const FormatException();
      }
      block(message['content'], message['annotations']);
      for (final s in items(data['search_info']?['search_results'])) {
        final marker = cite(s);
        if (marker.isNotEmpty) formatted.write(marker);
      }
    } else if (data['output'] is List) {
      for (final item in items(data['output'])) {
        if (item['type'] == 'web_search_call' && item['status'] == 'failed') {
          throw const FormatException();
        }
        if (item['type'] != 'message') continue;
        for (final part in items(item['content'])) {
          if (part['type'] == 'output_text') {
            block(part['text'], part['annotations']);
          }
        }
      }
    } else if (data['candidates'] is List) {
      final candidate = items(data['candidates']).first;
      if (candidate['finishReason'] == 'MAX_TOKENS') {
        throw const FormatException();
      }
      final metadata = candidate['groundingMetadata'];
      final chunks = items(metadata?['groundingChunks']).toList();
      if (allowGoogleSuggestions) {
        suggestions =
            metadata?['searchEntryPoint']?['renderedContent'] as String?;
      }
      final parts = items(candidate['content']['parts']).toList();
      for (final (index, part) in parts.indexed) {
        if (part['thought'] == true || part['text'] is! String) continue;
        final text = part['text'] as String;
        final bytes = utf8.encode(text);
        final links = <Map>[];
        for (final support in items(metadata?['groundingSupports'])) {
          final segment = support['segment'];
          if ((segment?['partIndex'] ?? 0) != index) continue;
          final end = segment?['endIndex'];
          // Gemini segment offsets are UTF-8 byte positions, not UTF-16.
          int? offset;
          if (end is int && end >= 0) {
            if (end <= bytes.length) {
              offset = utf8
                  .decode(bytes.sublist(0, end), allowMalformed: true)
                  .runes
                  .length;
            }
          }
          for (final i
              in support['groundingChunkIndices'] as List? ?? const []) {
            if (i is int &&
                i >= 0 &&
                i < chunks.length &&
                chunks[i]['web'] is Map) {
              links.add({...chunks[i]['web'] as Map, 'end_index': offset});
            }
          }
        }
        block(text, links);
      }
      for (final chunk in chunks) {
        final web = chunk['web'];
        if (web is Map && !sources.containsKey(webLink(web['uri']))) {
          formatted.write(cite(web));
        }
      }
    } else {
      for (final item in items(data['content'])) {
        if (item['type'] == 'web_search_tool_result' &&
            item['content'] is Map) {
          throw const FormatException();
        }
        if (item['type'] == 'text') block(item['text'], item['citations']);
      }
    }
    if (raw.toString().trim().isEmpty) throw const FormatException();
    return WebAnswer._(
      raw.toString().trim(),
      formatted.toString().trim(),
      List.unmodifiable(sources.values),
      suggestions,
    );
  }
}
