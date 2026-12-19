import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:mime/mime.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'vault/transport.dart';

const coverFormats = {
  '.png',
  '.jpg',
  '.jpeg',
  '.jpe',
  '.webp',
  '.gif',
  '.bmp',
  '.avif',
  '.heif',
  '.heic',
  '.tiff',
  '.tif',
  '.ico',
  '.svg',
  '.svg+xml',
};

// Some MOBI blobs have no declared media type and were imported with
// the extension ".octet-stream". Do not trust a generic binary extension.
Future<String?> coverFormat(File file) async {
  final input = await file.open();
  try {
    final header = await input.read(defaultMagicNumbersMaxLength);
    final mime = lookupMimeType('', headerBytes: header);
    if (mime != null) {
      if (!mime.startsWith('image/')) return null;
      final format = '.${mime.substring(6)}';
      return coverFormats.contains(format) ? format : null;
    }
    final extension = p.extension(file.path).toLowerCase();
    return const {
          '.bmp',
          '.ico',
          '.svg',
          '.svg+xml',
          '.avif',
          '.heic',
          '.heif',
        }.contains(extension)
        ? extension
        : null;
  } finally {
    await input.close();
  }
}

// Only a direct child of the local cover directory can be a sync source.
// Never use a remote path or follow a link to a different local file.
Future<File?> localCover(Directory directory, String? relative) async {
  if (relative == null || relative.isEmpty) return null;
  final name = p.posix.basename(relative);
  if (relative != 'cover/$name' ||
      name.contains('\\') ||
      name.contains(':') ||
      p.basename(name) != name ||
      !{
        ...coverFormats,
        '.octet-stream',
      }.contains(p.extension(name).toLowerCase())) {
    return null;
  }
  if (await FileSystemEntity.type(directory.path, followLinks: false) !=
      FileSystemEntityType.directory) {
    return null;
  }
  final file = File(p.join(directory.path, name));
  return await FileSystemEntity.type(file.path, followLinks: false) ==
          FileSystemEntityType.file
      ? file
      : null;
}

// A new path also gives Flutter's FileImage cache a new key. Switch the
// database pointer only after all bytes have been saved successfully.
Future<File> newCoverFile(Directory directory, String format) async {
  check(coverFormats.contains(format), '封面格式无效');
  await directory.create(recursive: true);
  check(
    await FileSystemEntity.type(directory.path, followLinks: false) ==
        FileSystemEntityType.directory,
    '封面目录无效',
  );
  return File(p.join(directory.path, 'vault-${token()}$format'));
}

Future<void> removeUnusedCover(
  Database db,
  Directory covers,
  String? old,
) async {
  if (old == null || old.isEmpty) return;
  try {
    final file = await localCover(covers, old);
    if (file == null) return;
    final users = await db.query(
      'tb_books',
      columns: ['id'],
      where: 'cover_path = ?',
      whereArgs: [old],
      limit: 1,
    );
    if (users.isEmpty) await file.delete();
  } on FileSystemException {
    // Cleanup is best effort after the new cover has already been committed.
  } on DatabaseException {
    // Do not report a failed save or delete a possibly shared image.
  }
}

class CoverError implements Exception {
  const CoverError(this.message);
  final String message;
}

/// Decode before showing the preview, and commit those exact pixels. A file
/// selected in the picker may have changed or disappeared by the time we save.
class PreparedCover {
  PreparedCover._(this.png);
  final Uint8List png;
  static const maxBytes = 32 * 1024 * 1024;
  static const _invalid = CoverError('无法读取这张图片，请换一张有效的封面。');
  static const _large = CoverError('图片过大，请选择 32 MB、4800 万像素以内的图片。');

  static Future<PreparedCover> fromFile(File file) async {
    final size = await file.length();
    if (size <= 0) throw _invalid;
    if (size > maxBytes) throw _large;
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in file.openRead(0, size)) {
      bytes.add(chunk);
    }
    return fromBytes(bytes.takeBytes());
  }

  static Future<PreparedCover> fromBytes(Uint8List bytes) async {
    if (bytes.isEmpty) throw _invalid;
    if (bytes.length > maxBytes) throw _large;
    ui.ImmutableBuffer? buffer;
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    ui.Image? frame;
    try {
      buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      final w = descriptor.width, h = descriptor.height;
      if (w < 1 || h < 1) throw _invalid;
      if (w > 16384 || h > 16384 || w * h > 48000000) throw _large;
      // A single, bounded PNG works on all readers, including when the input
      // was an animated image or in a platform-specific photo format.
      final scale = (2400 / (w > h ? w : h)).clamp(0.0, 1.0);
      codec = await descriptor.instantiateCodec(
        targetWidth: (w * scale).round().clamp(1, w),
        targetHeight: (h * scale).round().clamp(1, h),
      );
      frame = (await codec.getNextFrame()).image;
      final data = await frame.toByteData(format: ui.ImageByteFormat.png);
      if (data == null || data.lengthInBytes == 0) throw _invalid;
      return PreparedCover._(Uint8List.sublistView(data).asUnmodifiableView());
    } on CoverError {
      rethrow;
    } catch (_) {
      throw _invalid;
    } finally {
      frame?.dispose();
      codec?.dispose();
      descriptor?.dispose();
      buffer?.dispose();
    }
  }

  Future<String> apply(
    Database db,
    Directory directory, {
    required int bookId,
    required String filePath,
    required String previous,
  }) => _commitCover(
    db,
    directory,
    bookId,
    previous,
    '.png',
    (file) => file.writeAsBytes(png, flush: true),
    filePath: filePath,
  );
}

// Update only the artwork. Saving a stale Book would also overwrite progress
// or metadata that another device just changed.
Future<String> replaceBookCover(
  Database db,
  Directory directory,
  int bookId,
  String previous,
  File source,
) async {
  final format = await coverFormat(source);
  check(format != null, '无法识别封面图片');
  return _commitCover(
    db,
    directory,
    bookId,
    previous,
    format!,
    (file) => source.copy(file.path),
  );
}

Future<String> _commitCover(
  Database db,
  Directory directory,
  int bookId,
  String previous,
  String format,
  Future<File> Function(File) write, {
  String? filePath,
}) async {
  final file = await newCoverFile(directory, format);
  final relative = 'cover/${p.basename(file.path)}';
  try {
    await write(file);
    check(await file.length() > 0, '封面图片为空');
    final count = await db.update(
      'tb_books',
      {'cover_path': relative},
      where:
          "id = ? AND is_deleted = 0 AND COALESCE(cover_path, '') = ?"
          "${filePath == null ? '' : ' AND file_path = ?'}",
      whereArgs: [bookId, previous, if (filePath != null) filePath],
    );
    check(count == 1, '书籍或封面已发生变化，请重新打开书籍详情。');
  } catch (_) {
    if (await file.exists()) await file.delete();
    rethrow;
  }
  await removeUnusedCover(db, directory, previous);
  return relative;
}
