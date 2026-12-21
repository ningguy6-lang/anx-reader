import 'package:anx_reader/service/local_library/files.dart';

import 'dart:convert';
import 'dart:io';

import 'package:anx_reader/models/book.dart';
import 'package:anx_reader/service/ai/privacy.dart';
import 'package:anx_reader/service/book_cover.dart';
import 'package:anx_reader/service/vault/library.dart'
    show bookFile, fileStamp, fillCloudBook;
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';

import 'config.dart';
import 'conversion_client.dart';

const _changed = ConversionFailure('原书已被更换或移除，请重新选择 PDF。');

class PdfSource {
  const PdfSource._(this.book, this.file, this.stat);
  final Book book;
  final File file;
  final FileStat stat;

  static Future<PdfSource> inspect(Book book, Directory books) async {
    if (book.isDeleted ||
        p.extension(book.filePath).toLowerCase() != '.pdf' ||
        await FileSystemEntity.type(books.path, followLinks: false) !=
            FileSystemEntityType.directory) {
      throw _changed;
    }
    final file = bookFile(books, book.filePath);
    final stat = await file.stat();
    if (await FileSystemEntity.type(file.path, followLinks: false) !=
            FileSystemEntityType.file ||
        stat.size < 5) {
      throw _changed;
    }
    if (!latin1.decode(await file.contentBytes(1024)).contains('%PDF-')) {
      throw const ConversionFailure('所选文件缺少 PDF 标记，未发送文件。');
    }
    return PdfSource._(book.copyWith(), file, stat);
  }

  Future<Book> _current(DatabaseExecutor db) async {
    final row = await db.query(
      'tb_books',
      where: 'id = ? AND file_path = ? AND is_deleted = 0',
      whereArgs: [book.id, book.filePath],
    );
    if (row.length != 1 ||
        await FileSystemEntity.type(file.path, followLinks: false) !=
            FileSystemEntityType.file ||
        fileStamp(await file.stat()) != fileStamp(stat)) {
      throw _changed;
    }
    return Book.fromDb(row.single);
  }

  /// The original is read-only. Only the validated EPUB gets a library entry.
  Future<bool> convert({
    required ConversionConfig config,
    required Database db,
    required Directory temp,
    required Directory covers,
    required CancelToken cancel,
    required ConversionProgress progress,
    required void Function() onCommit,
  }) async {
    final work = file.protectedContent
        ? await LibraryObjects.current!.root.createTemp('.anx-import-')
        : await temp.createTemp('anx-conversion-');
    try {
      final before = await _current(db);
      if (cancel.isCancelled) throw cancel.cancelError!;
      final epub = await ConversionClient(
        config,
        cancel,
        progress,
        bookKey: before.privacyKey,
      ).run(file, work, '${before.title}（重排版）', before.author, stat.modified);
      final digest = (await md5.bind(epub.openContent()).first).toString();
      final current = await _current(db);
      if (cancel.isCancelled) throw cancel.cancelError!;
      onCommit();
      if (await fillCloudBook(db, file.parent, epub)) return false;
      return await _insert(db, covers, current, epub, digest);
    } finally {
      await work.delete(recursive: true);
    }
  }

  Future<bool> _insert(
    Database db,
    Directory covers,
    Book current,
    File epub,
    String digest,
  ) async {
    final filename = '${const Uuid().v4()}.epub';
    final target = File(p.join(file.parent.path, filename));
    File? image;
    bool saved = false;
    try {
      await epub.copyContent(target);
      final cover = await localCover(covers, current.coverPath);
      if (cover != null) {
        final format = await coverFormat(cover);
        if (format != null) {
          image = await newCoverFile(covers, format);
          await cover.copyContent(image);
        }
      }
      // The shelf uses the cover path as a Hero tag even for fallback artwork.
      final coverPath = image == null
          ? 'cover/$filename.png'
          : 'cover/${p.basename(image.path)}';
      saved = await db.transaction((tx) async {
        final source = await _current(tx);
        final duplicates = await tx.query(
          'tb_books',
          columns: ['id'],
          where: 'file_md5 = ? AND is_deleted = 0',
          whereArgs: [digest],
          limit: 1,
        );
        if (duplicates.isNotEmpty) return false;
        final now = DateTime.now();
        final converted = Book(
          id: -1,
          title: '${source.title}（重排版）',
          author: source.author,
          coverPath: coverPath,
          filePath: 'file/$filename',
          description: source.description,
          groupId: source.groupId,
          md5: digest,
          lastReadPosition: '',
          readingPercentage: 0,
          rating: 0,
          isDeleted: false,
          createTime: now,
          updateTime: now,
        );
        final id = await tx.insert('tb_books', converted.toMap());
        if (id <= 0) throw const ConversionFailure('无法添加到书架。');
        return true;
      });
      return saved;
    } finally {
      if (!saved) {
        if (await target.exists()) await target.delete();
        if (image != null && await image.exists()) await image.delete();
      }
    }
  }
}
