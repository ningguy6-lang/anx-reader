import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:html/parser.dart' as html;
import 'package:path/path.dart' as p;
import 'package:xml/xml.dart';

import 'config.dart';

// Converted books should be self-contained. The reader WebView enables
// scripts for its own controls, so reject active content before importing.
void _checkMarkup(String markup) {
  const unsafe = ConversionFailure('EPUB 含有脚本或外部加载的内容，请让转换服务生成静态 EPUB。');
  final document = html.parse(markup);
  for (final node in document.querySelectorAll('*')) {
    final tag = node.localName;
    if (const {
          'script',
          'iframe',
          'object',
          'embed',
          'base',
          'form',
          'frame',
        }.contains(tag) ||
        (tag == 'meta' &&
            node.attributes['http-equiv']?.toLowerCase() == 'refresh')) {
      throw unsafe;
    }
    for (final attr in node.attributes.entries) {
      final name = attr.key.toString().toLowerCase().split(':').last;
      if (name.startsWith('on') || name == 'srcdoc') throw unsafe;
      if (!const {'href', 'src', 'poster', 'srcset'}.contains(name)) continue;
      final value = attr.value
          .replaceAll(RegExp(r'[\x00-\x20]'), '')
          .toLowerCase();
      if (value.startsWith('javascript:') ||
          value.startsWith('data:text/html')) {
        throw unsafe;
      }
      if (tag != 'a' && (value.startsWith('//') || value.contains('://'))) {
        throw unsafe;
      }
    }
  }
}

/// Read the package and its spine in place. Never extract server paths.
void checkEpub(File file, {AbstractFileHandle? stream}) {
  const invalid = ConversionFailure('返回的文件不是可阅读的 EPUB，请检查接口格式或重试。');
  final input = stream == null
      ? InputFileStream(file.path)
      : InputFileStream.withFileHandle(stream);
  try {
    final decoder = ZipDecoder();
    final archive = decoder.decodeStream(input, verify: true);
    var total = 0;
    if (archive.length > 50000 ||
        archive.length != decoder.directory.fileHeaders.length) {
      throw invalid;
    }
    for (final entry in archive) {
      total += entry.size;
      if (entry.isSymbolicLink ||
          entry.name.startsWith('/') ||
          entry.name.contains('\\') ||
          entry.name.split('/').contains('..') ||
          total > 2 * 1024 * 1024 * 1024) {
        throw invalid;
      }
    }
    String readText(String path, int max) {
      final item = archive.findFile(path);
      if (item == null || !item.isFile || item.size <= 0 || item.size > max) {
        throw invalid;
      }
      final bytes = item.readBytes();
      if (bytes == null || bytes.length != item.size) throw invalid;
      item.clear();
      return utf8.decode(bytes);
    }

    if (readText('mimetype', 64).trim() != 'application/epub+zip') {
      throw invalid;
    }
    final container = XmlDocument.parse(
      readText('META-INF/container.xml', 65536),
    );
    final opf = container
        .findAllElements('rootfile')
        .first
        .getAttribute('full-path');
    if (opf == null) throw invalid;
    final package = XmlDocument.parse(readText(opf, 4 * 1024 * 1024));
    final manifest = {
      for (final item
          in package.findAllElements('manifest').first.findElements('item'))
        item.getAttribute('id'): item,
    };
    final spine = package
        .findAllElements('spine')
        .first
        .findElements('itemref');
    if (spine.isEmpty) throw invalid;
    const readable = {'application/xhtml+xml', 'text/html'};
    final checked = <String>{};
    for (final item in manifest.values) {
      final type = item.getAttribute('media-type');
      if (!readable.contains(type) && type != 'image/svg+xml') continue;
      final href = item.getAttribute('href');
      if (href == null) throw invalid;
      final path = p.posix.normalize(
        p.posix.join(
          p.posix.dirname(opf),
          Uri.decodeComponent(href.split('#').first),
        ),
      );
      if (!checked.add(path)) continue;
      final body = readText(path, 32 * 1024 * 1024);
      if (readable.contains(type) &&
          !body.contains(RegExp(r'<body\b', caseSensitive: false))) {
        throw invalid;
      }
      _checkMarkup(body);
    }
    for (final ref in spine) {
      final id = ref.getAttribute('idref');
      if (id == null ||
          !readable.contains(manifest[id]?.getAttribute('media-type'))) {
        throw invalid;
      }
    }
  } on ConversionFailure {
    rethrow;
  } catch (_) {
    throw invalid;
  } finally {
    input.closeSync();
  }
}
