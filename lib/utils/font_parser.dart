import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

const maxFontSize = 64 * 1024 * 1024;

/// Read only the SFNT directory and name table when listing local fonts.
/// Reject truncated or unrelated files before passing them to either renderer.
Future<String> readFontLabel(
  File file, {
  required String language,
  String? originalName,
}) async {
  const invalid = FormatException('无法读取此字体，请选择有效的 TTF 或 OTF 文件');
  final input = await file.open();
  try {
    final size = await input.length();
    if (size < 12 || size > maxFontSize) throw invalid;
    Future<ByteData> read(int length) async {
      final bytes = await input.read(length);
      if (bytes.length != length) throw invalid;
      return ByteData.sublistView(bytes);
    }

    final header = await read(12);
    if (!const {
      0x00010000,
      0x4f54544f,
      0x74727565,
    }.contains(header.getUint32(0))) {
      throw invalid;
    }
    final count = header.getUint16(4);
    if (count == 0 || count > 4096 || 12 + count * 16 > size) throw invalid;
    final directory = await read(count * 16);
    final tables = <String, (int, int)>{};
    for (var i = 0; i < count; i++) {
      final pos = i * 16;
      final tag = String.fromCharCodes(
        directory.buffer.asUint8List(directory.offsetInBytes + pos, 4),
      );
      final start = directory.getUint32(pos + 8);
      final length = directory.getUint32(pos + 12);
      if (start + length > size || start < 12 + count * 16) throw invalid;
      if (length > 0) tables[tag] = (start, length);
    }
    if (!const [
          'head',
          'cmap',
          'maxp',
          'name',
          'hhea',
          'hmtx',
        ].every(tables.containsKey) ||
        !const ['glyf', 'CFF ', 'CFF2'].any(tables.containsKey)) {
      throw invalid;
    }
    final (start, length) = tables['name']!;
    if (length < 6 || length > 4 * 1024 * 1024) throw invalid;
    await input.setPosition(start);
    final data = await read(length);
    final records = data.getUint16(2);
    final strings = data.getUint16(4);
    if (strings < 6 + records * 12 || strings > length) throw invalid;
    String? best;
    var bestScore = -1;
    for (var i = 0; i < records; i++) {
      final pos = 6 + i * 12;
      final platform = data.getUint16(pos);
      final lang = data.getUint16(pos + 4);
      final kind = data.getUint16(pos + 6);
      if ((platform != 3 && platform != 0) || (kind != 4 && kind != 1)) {
        continue;
      }
      final len = data.getUint16(pos + 8);
      final offset = strings + data.getUint16(pos + 10);
      if (len == 0 || len.isOdd || len > 512 || offset + len > length) continue;
      final score =
          (language == 'zh' && (lang & 0x3ff) == 4
              ? 4
              : lang == 1033
              ? 2
              : 0) +
          (kind == 4 ? 1 : 0);
      if (score <= bestScore) continue;
      final label = String.fromCharCodes([
        for (var j = 0; j < len; j += 2) data.getUint16(offset + j),
      ]).replaceAll(RegExp(r'[\x00-\x1f]'), '').trim();
      if (label.isNotEmpty) {
        best = label;
        bestScore = score;
      }
    }
    return best ??
        p
            .basenameWithoutExtension(originalName ?? file.path)
            .replaceFirst(RegExp(r'--[a-f0-9]{64}$'), '');
  } finally {
    await input.close();
  }
}
