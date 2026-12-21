import 'dart:convert';
import 'dart:io';

import 'package:anx_reader/service/local_library/scratch.dart';
import 'package:anx_reader/service/local_library/files.dart';

import 'package:anx_reader/service/convert_to_epub/generate_toc.dart';
import 'package:anx_reader/service/convert_to_epub/section.dart';
import 'package:anx_reader/utils/get_path/get_temp_dir.dart';
import 'package:archive/archive_io.dart';
import 'package:uuid/uuid.dart';

String _escapeXml(String value) {
  return value
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&apos;');
}

Future<File> createEpub(
  String titleString,
  String authorString,
  List<Section> sections, {
  Directory? workspace,
}) async {
  final cacheDir = workspace ?? await getAnxTempDir();
  final zipFile = File('${cacheDir.path}/${const Uuid().v4()}.epub');
  final scratch = zipFile.protectedContent
      ? await SealedScratch.create(cacheDir)
      : null;
  final encoder = ZipFileEncoder();
  void add(String name, String text, {bool store = false}) {
    final file = ArchiveFile.bytes(name, utf8.encode(text));
    if (store) file.compression = CompressionType.none;
    encoder.addArchiveFile(file);
  }

  try {
    encoder.createWithStream(
      scratch == null
          ? OutputFileStream(zipFile.path)
          : OutputFileStream.withFileHandle(scratch),
    );
    try {
      // Emit one entry at a time. Never unpack a plaintext chapter tree.
      add('mimetype', 'application/epub+zip', store: true);
      add('META-INF/container.xml', '''<?xml version="1.0" encoding="utf-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>''');

      final manifestItems = List.generate(
        sections.length,
        (index) =>
            '    <item id="item$index" href="xhtml/$index.xhtml" media-type="application/xhtml+xml"/>',
      ).join('\n');
      final spineItems = List.generate(
        sections.length,
        (index) => '    <itemref idref="item$index"/>',
      ).join('\n');

      add('OEBPS/content.opf', '''<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="pub-id">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>${_escapeXml(titleString)}</dc:title>
    <dc:creator>${_escapeXml(authorString)}</dc:creator>
    <dc:identifier id="pub-id">urn:uuid:${const Uuid().v4()}</dc:identifier>
  </metadata>

  <manifest>
    <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
    <item id="css" href="style.css" media-type="text/css"/>
    $manifestItems
  </manifest>

  <spine toc="ncx">
    $spineItems
  </spine>
</package>''');

      add('OEBPS/toc.ncx', '''<?xml version="1.0" encoding="utf-8"?>
<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1" xml:lang="zh-CN">
  <head>
    <meta name="dtb:uid" content="urn:uuid:${const Uuid().v4()}"/>
    <meta name="dtb:depth" content="1"/>
    <meta name="dtb:totalPageCount" content="${sections.length}"/>
  </head>
  <docTitle>
    <text>${_escapeXml(titleString)}</text>
  </docTitle>
  <navMap>
    ${generateNestedToc(sections)}
  </navMap>
</ncx>''');

      add('OEBPS/style.css', 'body {}');
      for (var i = 0; i < sections.length; i++) {
        final rawTitle = sections[i].title.trim();
        final level = sections[i].level.clamp(1, 6);
        final content = sections[i].content;

        final heading = rawTitle.isEmpty
            ? ''
            : '    <h$level>${_escapeXml(rawTitle)}</h$level>';

        final paragraphLines = content
            .split('\n')
            .map((e) => e.trim())
            .where((line) => line.isNotEmpty)
            .map((line) => '    <p>${_escapeXml(line)}</p>')
            .toList();

        final bodyBuffer = StringBuffer();
        if (heading.isNotEmpty) {
          bodyBuffer.writeln(heading);
        }
        for (final line in paragraphLines) {
          bodyBuffer.writeln(line);
        }

        final bodyContent = bodyBuffer.toString().trimRight();

        add('OEBPS/xhtml/$i.xhtml', '''<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
  <head>
    <title>${_escapeXml(rawTitle.isEmpty ? titleString : rawTitle)}</title>
  </head>
  <body>
${bodyContent.isEmpty ? '' : '$bodyContent\n'}
  </body>
</html>''');
      }
    } finally {
      await encoder.close();
    }
    if (scratch != null) {
      await zipFile.storeContent(scratch.length, scratch.asStream());
    }
    return zipFile;
  } catch (_) {
    if (await zipFile.exists()) await zipFile.delete();
    rethrow;
  } finally {
    scratch?.dispose();
  }
}
