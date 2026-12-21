import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:html/dom.dart';
import 'package:html/parser.dart' as html;

import 'config.dart';

String _xml(String text) => const HtmlEscape().convert(
  text.replaceAll(RegExp(r'[\x00-\x08\x0b\x0c\x0e-\x1f\ufffe\uffff]'), ''),
);

String _page(String label, String body) =>
    '''<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
<head><title>${_xml(label)}</title><link rel="stylesheet" href="style.css" type="text/css"/></head>
<body>$body</body></html>''';

/// Marker returns HTML and a map of base64 images. Build a new document from
/// allowed elements, never copying URLs, styles, event handlers or filenames.
class MarkerEpub {
  MarkerEpub(this.title, this.author);
  final String title, author;
  final _zip = ZipEncoder();
  final _manifest = StringBuffer();
  final _spine = StringBuffer();
  final _toc = StringBuffer();
  final _body = StringBuffer();
  final _imageNames = <String, String>{};
  late Map _images;
  String _heading = '';
  int _count = 0;
  bool _hasContent = false;

  static const _allowed = {
    'p',
    'h1',
    'h2',
    'h3',
    'h4',
    'h5',
    'h6',
    'ul',
    'ol',
    'li',
    'em',
    'i',
    'b',
    'strong',
    'blockquote',
    'sup',
    'sub',
    'pre',
    'code',
    'table',
    'thead',
    'tbody',
    'tfoot',
    'th',
    'td',
    'tr',
    'caption',
    'figure',
    'figcaption',
    's',
    'u',
    'small',
    'del',
    'dl',
    'dt',
    'dd',
    'ruby',
    'rt',
    'rp',
    'mark',
    'br',
    'hr',
  };

  void _image(Element element) {
    final src = element.attributes['src'];
    final alt = _xml(element.attributes['alt'] ?? '');
    final data = _images[src];
    if (src == null || data is! String || data.isEmpty) {
      _body.write(alt);
      if (alt.isNotEmpty) _hasContent = true;
      return;
    }
    final name = _imageNames.putIfAbsent(src, () {
      final bytes = base64Decode(data);
      final ext = switch (bytes) {
        [0xff, 0xd8, 0xff, ...] => 'jpeg',
        [137, 80, 78, 71, 13, 10, 26, 10, ...] => 'png',
        [71, 73, 70, 56, ...] => 'gif',
        [82, 73, 70, 70, _, _, _, _, 87, 69, 66, 80, ...] => 'webp',
        _ => throw const ConversionFailure('转换服务返回了不支持的图片格式。'),
      };
      final id = 'image${_imageNames.length}';
      final path = 'images/$id.$ext';
      _zip.add(
        ArchiveFile.bytes('EPUB/$path', bytes)
          ..compression = CompressionType.none,
      );
      _manifest.writeln(
        '<item id="$id" href="$path" media-type="image/$ext"/>',
      );
      return path;
    });
    _body.write('<img src="$name" alt="$alt"/>');
    _hasContent = true;
  }

  void _render(Node node, {bool block = true}) {
    if (node is Text) {
      _body.write(_xml(node.data));
      if (node.data.trim().isNotEmpty) _hasContent = true;
      return;
    }
    if (node is! Element) return;
    final tag = node.localName;
    if (const {
      'script',
      'style',
      'form',
      'object',
      'iframe',
      'svg',
      'embed',
      'template',
      'noscript',
      'video',
      'audio',
      'head',
    }.contains(tag)) {
      return;
    }
    if (tag == 'img') return _image(node);
    if (tag == 'br' || tag == 'hr') {
      _body.write('<$tag/>');
      return;
    }
    final heading = const {'h1', 'h2', 'h3'}.contains(tag);
    if (block && (heading || _body.length >= 64000)) _flush();
    if (block && heading) _heading = node.text.trim();
    final keep = _allowed.contains(tag);
    if (keep) {
      _body.write('<$tag');
      if (tag == 'td' || tag == 'th') {
        for (final key in ['rowspan', 'colspan']) {
          final value = int.tryParse(node.attributes[key] ?? '') ?? 0;
          if (value > 1 && value <= 1000) _body.write(' $key="$value"');
        }
      }
      _body.write('>');
    }
    for (final child in node.nodes) {
      _render(child, block: block && !keep);
    }
    if (keep) _body.write('</$tag>');
    if (tag == 'div' && !block) _body.write('<br/>');
  }

  void _flush() {
    if (!_hasContent) {
      _body.clear();
      return;
    }
    final label = _heading.isNotEmpty
        ? _heading
        : _count == 0
        ? title
        : '$title · ${_count + 1}';
    final id = 'chapter${++_count}';
    _zip.add(
      ArchiveFile.string('EPUB/$id.xhtml', _page(label, _body.toString())),
    );
    _manifest.writeln(
      '<item id="$id" href="$id.xhtml" media-type="application/xhtml+xml"/>',
    );
    _spine.writeln('<itemref idref="$id"/>');
    _toc.writeln('<li><a href="$id.xhtml">${_xml(label)}</a></li>');
    _body.clear();
    _heading = '';
    _hasContent = false;
  }

  void write(
    Map<String, dynamic> result,
    File output,
    DateTime modified, {
    AbstractFileHandle? stream,
  }) {
    final markup = result['output'] ?? result['html'];
    if (result['success'] == false ||
        markup is! String ||
        markup.trim().isEmpty ||
        (result['format'] != null && result['format'] != 'html')) {
      throw const ConversionFailure('服务未返回有效的 HTML 排版结果，请检查接口和 PDF。');
    }
    _images = result['images'] as Map? ?? const {};
    final body = html.parse(markup).body;
    final target = stream == null
        ? OutputFileStream(output.path)
        : OutputFileStream.withFileHandle(stream);
    try {
      // Use a stable timestamp and identifier so repeats can be deduplicated.
      _zip.startEncode(target, modified: modified);
      _zip.add(
        ArchiveFile.string('mimetype', 'application/epub+zip')
          ..compression = CompressionType.none,
      );
      _zip.add(
        ArchiveFile.string(
          'META-INF/container.xml',
          '''<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
<rootfiles><rootfile full-path="EPUB/book.opf" media-type="application/oebps-package+xml"/></rootfiles></container>''',
        ),
      );
      for (final node in body?.nodes ?? const <Node>[]) {
        _render(node);
      }
      _flush();
      if (_count == 0) throw const ConversionFailure('未提取到正文或图片，请检查扫描件识别设置。');
      _zip.add(
        ArchiveFile.string('EPUB/style.css', '''
img { max-width: 100%; height: auto; }
figure { margin: 1em 0; text-align: center; }
figcaption, caption { font-size: .9em; }
table { max-width: 100%; border-collapse: collapse; }
th, td { padding: .3em; border: 1px solid currentColor; overflow-wrap: anywhere; }
pre { white-space: pre-wrap; }
'''),
      );
      _zip.add(
        ArchiveFile.string(
          'EPUB/nav.xhtml',
          _page('目录', '<nav epub:type="toc"><h1>目录</h1><ol>$_toc</ol></nav>'),
        ),
      );
      final stamp = modified.toUtc().toIso8601String().split('.').first;
      final identifier = sha256.convert(utf8.encode(markup));
      _zip.add(
        ArchiveFile.string(
          'EPUB/book.opf',
          '''<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">
<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
<dc:identifier id="id">urn:sha256:$identifier</dc:identifier>
<dc:title>${_xml(title)}</dc:title><dc:creator>${_xml(author)}</dc:creator>
<dc:language>und</dc:language><meta property="dcterms:modified">${stamp}Z</meta>
</metadata>
<manifest>
<item id="toc" properties="nav" href="nav.xhtml" media-type="application/xhtml+xml"/>
<item id="css" href="style.css" media-type="text/css"/>
$_manifest</manifest><spine>$_spine</spine></package>''',
        ),
      );
      _zip.endEncode();
    } finally {
      target.closeSync();
    }
  }
}
