import 'dart:io';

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
  }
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
  final file = await newCoverFile(directory, format!);
  final relative = 'cover/${p.basename(file.path)}';
  try {
    await source.copy(file.path);
    check(await file.length() > 0, '封面图片为空');
    final count = await db.update(
      'tb_books',
      {'cover_path': relative},
      where: "id = ? AND is_deleted = 0 AND COALESCE(cover_path, '') = ?",
      whereArgs: [bookId, previous],
    );
    check(count == 1, '封面已发生变化，请重新打开书籍详情');
  } catch (_) {
    if (await file.exists()) await file.delete();
    rethrow;
  }
  await removeUnusedCover(db, directory, previous);
  return relative;
}
