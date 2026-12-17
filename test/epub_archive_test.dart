import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:anx_reader/service/convert_to_epub/create_epub.dart';
import 'package:anx_reader/service/convert_to_epub/section.dart';
import 'package:anx_reader/utils/book_metadata/epub_metadata.dart';
import 'package:archive/archive.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'EPUB container, metadata and UTF-8 chapter survive ZIP round trip',
    () async {
      final temp = await Directory.systemTemp.createTemp('anx-epub-');
      addTearDown(() => temp.delete(recursive: true));
      const channel = MethodChannel('plugins.flutter.io/path_provider');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async => temp.path);
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final book = await createEpub('白天的月亮', 'A & B', [
        Section('桥', '月亮在桥上。', 1),
      ]);
      final bytes = await book.readAsBytes();
      final zip = ZipDecoder().decodeBytes(bytes);
      expect(zip.first.name, 'mimetype');
      expect(ByteData.sublistView(bytes).getUint16(8, Endian.little), 0);
      expect(utf8.decode(zip.first.content), 'application/epub+zip');
      expect(
        utf8.decode(zip.findFile('OEBPS/xhtml/0.xhtml')!.content),
        contains('月亮在桥上。'),
      );
      final metadata = await readEpubMetadata(book);
      expect(metadata.title, '白天的月亮');
      expect(metadata.author, 'A & B');
    },
  );
}
