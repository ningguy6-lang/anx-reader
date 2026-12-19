import 'dart:io';
import 'dart:typed_data';

import 'package:anx_reader/dao/database.dart';
import 'package:anx_reader/service/book_cover.dart';
import 'package:anx_reader/service/vault/key.dart';
import 'package:anx_reader/service/vault/library.dart';
import 'package:anx_reader/service/vault/transport.dart';
import 'package:anx_reader/service/vault/vault.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'vault_test.dart' show Memory;

class _Remote extends Memory {
  final reads = <String>[];
  final writes = <String>[];

  @override
  Future<BookResponse> openBook(
    String name,
    int length, {
    int offset = 0,
    String? tag,
  }) {
    reads.add(name);
    return super.openBook(name, length, offset: offset, tag: tag);
  }

  @override
  Future<void> putBook(String name, File source) {
    writes.add(name);
    return super.putBook(name, source);
  }

  void clearLog() {
    reads.clear();
    writes.clear();
  }
}

class _Device {
  _Device(this.home, this.db, this.vault);
  final Directory home;
  final Database db;
  final Vault vault;
  Directory get books => Directory('${home.path}/file');
  Directory get covers => Directory('${home.path}/cover');
  Future<Json> row() async => (await db.query('tb_books')).single;
  Future<File> cover() async =>
      File('${home.path}/${(await row())['cover_path']}');
  Future<File> original() async => bookFile(books, (await row())['file_path']);
  Future<Result> sync() async =>
      vault.run(snapshot: await captureLibrary(db, books, covers: covers));
}

Uint8List _png(int red) => image.encodePng(
  image.Image(width: 12, height: 18)..setPixelRgb(0, 0, red, 5, 11),
);

void main() {
  late Directory temp;
  late _Remote remote;
  late _Device a, b;
  final initial = _png(20);

  Future<_Device> device(String name) async {
    final dir = await Directory('${temp.path}/$name').create();
    final db = await databaseFactoryFfi.openDatabase('${dir.path}/library.db');
    addTearDown(db.close);
    await db.execute(createBookSQL);
    await db.execute(createNoteSQL);
    await db.execute('ALTER TABLE tb_notes ADD COLUMN reader_note TEXT');
    await db.execute(createReadingTimeSQL);
    final cipher = PasswordCipher('Example-reader-123');
    addTearDown(cipher.dispose);
    return _Device(
      dir,
      db,
      Vault(remote, Directory('${dir.path}/vault'), cipher.call),
    );
  }

  setUp(() async {
    sqfliteFfiInit();
    temp = await Directory.systemTemp.createTemp('vault-covers-');
    addTearDown(() => temp.delete(recursive: true));
    remote = _Remote();
    a = await device('sender');
    b = await device('receiver');
    await a.books.create();
    await a.covers.create();
    await a.db.insert('tb_books', {
      'title': 'Test',
      'author': 'Author',
      'file_path': 'file/one.epub',
      'cover_path': 'cover/one.png',
      'is_deleted': 0,
      'reading_percentage': 0.4,
    });
    await (await a.original()).writeAsString('book contents');
    await (await a.cover()).writeAsBytes(initial);
  });

  test('new device downloads authenticated artwork only, then keeps it through local book removal', () async {
    final first = await a.sync();
    expect(remote.writes, hasLength(2));
    final coverName = remote.writes.singleWhere(
      (n) => remote.files[n]!.bytes.length == initial.length + 60,
    );
    final originalName = remote.writes.firstWhere((n) => n != coverName);
    expect(validId.hasMatch(coverName), true);
    expect(remote.files[coverName]!.bytes, isNot(containsAllInOrder(initial)));
    remote.clearLog();
    expect((await b.sync()).digest, first.digest);
    expect(remote.reads, [coverName]);
    expect(remote.writes, isEmpty);
    expect(await (await b.cover()).readAsBytes(), initial);
    expect(await (await b.original()).exists(), false);
    expect((await b.row())['reading_percentage'], 0.4);
    remote.clearLog();
    await b.sync();
    await a.sync();
    expect(remote.reads, isEmpty);
    expect(remote.writes, isEmpty);
    final path = (await b.row())['file_path'] as String;
    await b.vault.downloadBook(b.books, path);
    expect(remote.reads, [originalName]);
    await b.vault.removeLocalBook(b.books, path, verifyRemote: false);
    await b.sync();
    expect(await (await b.original()).exists(), false);
    expect(await (await b.cover()).readAsBytes(), initial);
    expect(remote.reads, [originalName]);
    expect(remote.writes, isEmpty);
  });

  test('change a cover without the book, keep the original ciphertext and repair a missing cached image', () async {
    await a.sync();
    await b.sync();
    final originalName = remote.writes.firstWhere(
      (n) => remote.files[n]!.bytes.length != initial.length + 60,
    );
    final original = remote.files[originalName];
    remote.clearLog();
    final updated = _png(91);
    final path = (await b.row())['cover_path'] as String;
    final source = await File('${temp.path}/chosen.png').writeAsBytes(updated);
    await replaceBookCover(b.db, b.covers, 1, path, source);
    expect(await (await b.original()).exists(), false);
    await b.sync();
    final coverName = remote.writes.single;
    expect(remote.reads, [coverName]);
    expect(remote.files[originalName], original);
    remote.clearLog();
    final before = await a.cover();
    await a.sync();
    final after = await a.cover();
    expect(after.path, isNot(before.path));
    expect(await after.readAsBytes(), updated);
    expect(remote.reads, [coverName]);
    expect(remote.writes, isEmpty);
    await after.delete();
    await a.sync();
    expect(remote.reads, [coverName, coverName]);
    expect(await (await a.cover()).readAsBytes(), updated);
    expect(remote.writes, isEmpty);
    remote.clearLog();
    await a.db.update('tb_books', {'title': 'New title'});
    await a.sync();
    await b.sync();
    expect(remote.reads, isEmpty);
    expect(remote.writes, isEmpty);
    expect((await b.row())['title'], 'New title');
  });

  test('approved preview syncs alone from a cloud-only book', () async {
    await a.sync();
    await b.sync();
    remote.clearLog();
    final row = await b.row();
    final preview = await PreparedCover.fromBytes(_png(59));
    await preview.apply(
      b.db,
      b.covers,
      bookId: row['id'] as int,
      filePath: row['file_path'] as String,
      previous: row['cover_path'] as String,
    );
    await b.sync();
    final object = remote.writes.single;
    expect(remote.files[object]!.bytes, isNot(containsAllInOrder(preview.png)));
    expect(await (await b.original()).exists(), isFalse);
    remote.clearLog();
    await a.sync();
    expect(await (await a.cover()).readAsBytes(), preview.png);
    expect(await (await a.original()).readAsString(), 'book contents');
    expect(remote.reads, [object]);
    expect(remote.writes, isEmpty);
    remote.clearLog();
    await b.sync();
    expect(remote.writes, isEmpty);
    expect(remote.reads, isEmpty);
  });

  test('a missing or modified cover cannot replace a valid image or block the shelf', () async {
    await a.sync();
    final name = remote.writes.singleWhere(
      (n) => remote.files[n]!.bytes.length == initial.length + 60,
    );
    final missing = remote.files.remove(name)!;
    expect((await b.sync()).missingCovers, 1);
    expect((await b.row())['title'], 'Test');
    expect(await (await b.original()).exists(), false);
    expect(await (await b.cover()).exists(), false);
    remote.files[name] = missing;
    expect((await b.sync()).missingCovers, 0);
    final previous = await b.cover();
    final replacement = _png(77);
    await (await a.cover()).writeAsBytes(replacement);
    await a.sync();
    final bad = remote.files[remote.writes.last]!.bytes;
    bad.last ^= 1;
    expect((await b.sync()).missingCovers, 1);
    expect((await b.cover()).path, previous.path);
    expect(await previous.readAsBytes(), initial);
    bad.last ^= 1;
    expect((await b.sync()).missingCovers, 0);
    expect(await (await b.cover()).readAsBytes(), replacement);
    expect(await (await b.original()).exists(), false);
  });

  test('MOBI generic image extensions are recognized from bytes, not trusted blindly', () async {
    final art = File('${a.covers.path}/art.octet-stream');
    await a.db.update('tb_books', {'cover_path': 'cover/art.octet-stream'});
    await art.writeAsString('not an image');
    final rows = await readLibrary(a.db, a.books);
    expect(rows.keys.where((k) => k.startsWith('cover/')), isEmpty);
    final jpeg = image.encodeJpg(image.Image(width: 20, height: 30));
    await art.writeAsBytes(jpeg);
    await a.sync();
    await b.sync();
    final result = await b.cover();
    expect(result.path, endsWith('.jpeg'));
    expect(await result.readAsBytes(), jpeg);
    expect(await (await b.original()).exists(), false);
  });

  test('only a real cover under cover/ may be uploaded', () async {
    final link = Link('${a.covers.path}/link.png');
    await link.create((await a.original()).path);
    for (final path in [
      'cover/../file/one.epub',
      'cover/link.png',
      'file/one.epub',
      'cover/blank.png',
    ]) {
      await a.db.update('tb_books', {'cover_path': path});
      final library = await readLibrary(a.db, a.books);
      expect(library.keys.where((s) => s.startsWith('cover/')), isEmpty);
    }
  });
}
