import 'package:anx_reader/service/local_library/files.dart';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:anx_reader/service/vault/library.dart' show fileStamp;
import 'package:anx_reader/utils/webView/epub_webview_controller.dart';

typedef SourceQuery = Future<Map> Function(Map<String, Object> query);
typedef SourceLocation = ({int index, String id});

class SourceRange {
  final String version, text, cfi;
  final int index, start, end;
  final int? page, total;
  final String? reason, digest, focusCfi;
  const SourceRange(
    this.version,
    this.index,
    this.text,
    this.cfi,
    this.start,
    this.end, {
    this.page,
    this.total,
    this.reason,
    this.digest,
    this.focusCfi,
  });
  bool get readable =>
      text.isNotEmpty &&
      cfi.isNotEmpty &&
      (reason == null || reason == 'truncated');
  String get label => page == null ? '第 ${index + 1} 节' : 'PDF 第 $page 页';
  Map<String, dynamic> toJson({bool includeText = true}) => {
    'version': version,
    'index': index,
    'page': page,
    'cfi': cfi,
    'start': start,
    'end': end,
    'total': total,
    'reason': reason,
    'digest': digest,
    if (focusCfi != null) 'focusCfi': focusCfi,
    if (includeText) 'text': text,
  };
  factory SourceRange.fromJson(Map m) => SourceRange(
    m['version'],
    m['index'] ?? -1,
    m['text'] ?? '',
    m['cfi'] ?? '',
    m['start'] ?? 0,
    m['end'] ?? 0,
    page: m['page'],
    total: m['total'],
    reason: m['reason'],
    digest: m['digest'],
    focusCfi: m['focusCfi'],
  );
  SourceRange excerpt(String value, {String? focus}) {
    final quote = normalize(value);
    if (!readable || quote.isEmpty || !text.contains(quote)) {
      throw const FormatException('引文与原文不一致');
    }
    return SourceRange(
      version,
      index,
      quote,
      cfi,
      start,
      end,
      page: page,
      total: total,
      focusCfi: focus,
      digest: sha256.convert(utf8.encode(text)).toString(),
    );
  }

  static String normalize(String text) =>
      text.replaceAll(RegExp(r'\s+'), ' ').trim();
}

abstract interface class SourceReader {
  Future<String> version();
  Future<({int current, List<SourceLocation> sections})> order();
  Future<SourceRange> read({
    int? index,
    String? href,
    String? cfi,
    int start = 0,
    int limit = 6000,
  });
  Future<SourceRange> cite(SourceRange passage, String quote);
  Future<bool> matches(SourceRange citation);
}

/// One open file and one renderer generation. No model or navigation capability
/// is exposed through SourceReader. Identical titles and DB IDs are irrelevant.
class ReadingSession implements SourceReader {
  ReadingSession(this.file, this.query, this.active)
    : _stamp = fileStamp(file.statSync());
  factory ReadingSession.web(
    File file,
    EpubWebViewController Function() web,
    bool Function() active,
  ) => ReadingSession(file, (query) async {
    final result = await web().callAsyncJavaScript(
      functionBody:
          'return JSON.stringify(await window.anxSource.read(${jsonEncode(query)}))',
    );
    final value = result.value;
    return (value is String ? jsonDecode(value) : value) as Map;
  }, active);
  final File file;
  final SourceQuery query;
  final bool Function() active;
  final String _stamp;
  Future<String>? _hash;
  void _check() {
    if (!active() || fileStamp(file.statSync()) != _stamp) {
      throw StateError('原书版本已改变，请重新打开');
    }
  }

  @override
  Future<String> version() async {
    _check();
    final hash = await (_hash ??= sha256
        .bind(file.openContent())
        .first
        .then((v) => v.toString()));
    _check();
    return hash;
  }

  @override
  Future<({int current, List<SourceLocation> sections})> order() async {
    _check();
    final value = await query({'kind': 'order'})
        .timeout(const Duration(seconds: 20));
    _check();
    final sections = [
      for (final m in value['sections'] as List)
        (index: m['index'] as int, id: m['id'] as String),
    ];
    if (sections.isEmpty ||
        sections.any((s) => s.index < 0) ||
        sections.map((s) => s.index).toSet().length != sections.length) {
      throw StateError('无法确定阅读顺序');
    }
    return (current: value['current'] as int? ?? -1, sections: sections);
  }

  @override
  Future<SourceRange> read({
    int? index,
    String? href,
    String? cfi,
    int start = 0,
    int limit = 6000,
  }) async {
    final hash = await version();
    Map raw;
    try {
      raw = await query({
        'kind': cfi != null
            ? 'quote'
            : href != null
            ? 'href'
            : index == null
            ? 'current'
            : 'section',
        if (index != null) 'index': index,
        if (href != null) 'href': href,
        if (cfi != null) 'cfi': cfi,
        'start': start,
        'limit': limit,
      }).timeout(const Duration(seconds: 30));
    } catch (_) {
      raw = {'reason': 'readError', 'index': index};
    }
    _check();
    final result = SourceRange.fromJson({...raw, 'version': hash});
    if (result.readable &&
        (result.index < 0 ||
            result.start < 0 ||
            result.end <= result.start ||
            (index != null && result.index != index) ||
            (cfi != null && cfi != result.cfi) ||
            (cfi == null &&
                (result.start != start || result.text.length > limit + 1)))) {
      throw StateError('取材位置不一致');
    }
    return result;
  }

  @override
  Future<SourceRange> cite(SourceRange passage, String quote) async {
    if (await version() != passage.version) throw StateError('原书已改变');
    final value = passage.excerpt(quote);
    if (value.text == passage.text) return value;
    final raw = await query({
      'kind': 'quote',
      'cfi': passage.cfi,
      'needle': value.text,
    }).timeout(const Duration(seconds: 30));
    _check();
    final focus = SourceRange.fromJson({...raw, 'version': passage.version});
    if (!focus.readable ||
        focus.text != value.text ||
        focus.index != passage.index ||
        focus.page != passage.page ||
        focus.start < passage.start ||
        focus.end > passage.end ||
        focus.end <= focus.start) {
      throw const FormatException('引文定位不唯一');
    }
    return passage.excerpt(value.text, focus: focus.cfi);
  }

  @override
  Future<bool> matches(SourceRange citation) async {
    try {
      if (!citation.readable || await version() != citation.version) {
        return false;
      }
      final resolved = await read(cfi: citation.cfi);
      if (citation.focusCfi != null) {
        final exact = await read(cfi: citation.focusCfi!);
        if (!exact.readable ||
            exact.index != resolved.index ||
            exact.page != resolved.page ||
            exact.text != citation.text ||
            exact.start < resolved.start ||
            exact.end > resolved.end) {
          return false;
        }
      }
      return resolved.readable &&
          resolved.index == citation.index &&
          resolved.page == citation.page &&
          resolved.start == citation.start &&
          resolved.end == citation.end &&
          (citation.digest == null
              ? resolved.text == citation.text
              : resolved.text.contains(citation.text) &&
                    citation.digest ==
                        sha256.convert(utf8.encode(resolved.text)).toString());
    } catch (_) {
      return false;
    }
  }
}
