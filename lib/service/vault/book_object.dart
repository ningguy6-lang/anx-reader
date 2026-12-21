import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../local_library/files.dart';
import 'library.dart';
import 'transport.dart';

typedef FrameCipher = Future<List<int>> Function(
  String context,
  List<int> data, {
  bool seal,
});
typedef BookProgress = void Function(int completed, int total);

const frameSize = 1024 * 1024;
final _contentKey = RegExp(r'^(?:book/|cover/[0-9a-f]{64}/)[0-9a-f]{64}$');
final _digest = RegExp(r'^[0-9a-f]{64}$');

// The journal key stays stable through edits. Each cover version binds
// both the owning book and the image digest into the frame authentication.
String objectKey(String key, Json value) =>
    key.startsWith('cover/') ? "$key/${value['sha256']}" : key;

// Only the encrypted manifest contains the framing parameters and hashes.
// Each frame has its own random nonce and tag, including the short last one.
class BookObject {
  BookObject(this.key, this.size, Json descriptor)
    : id = descriptor['id'] as String,
      name = (descriptor['name'] ?? descriptor['id']) as String,
      length = descriptor['length'] as int,
      digest = descriptor['sha256'] as String {
    check(
      _contentKey.hasMatch(key) &&
          size > 0 &&
          validId.hasMatch(id) &&
          validId.hasMatch(name) &&
          descriptor['version'] == 1 &&
          descriptor['chunk'] == frameSize &&
          _digest.hasMatch(digest) &&
          (length - size) % count == 0 &&
          (overhead == 40 || overhead == 60),
      '密文文件格式无效',
    );
  }
  factory BookObject.fromEvent(Json e) => BookObject(
    objectKey(e['key'], e['value']),
    e['value']['size'],
    e['object'],
  );

  final String key, id, name, digest;
  String get contentHash => key.split('/').last;
  final int size, length;
  int get count => (size + frameSize - 1) ~/ frameSize;
  int get overhead => (length - size) ~/ count;
  int get stride => frameSize + overhead;
}

// Neither network packets nor File.openRead() have cryptographic boundaries.
Stream<Uint8List> _frames(Stream<List<int>> source, int width) async* {
  var buffer = Uint8List(width);
  var used = 0;
  await for (final bytes in source) {
    var start = 0;
    while (start < bytes.length) {
      final take = math.min(bytes.length - start, width - used);
      buffer.setRange(used, used + take, bytes, start);
      used += take;
      start += take;
      if (used == width) {
        yield buffer;
        used = 0;
        buffer = Uint8List(width);
      }
    }
  }
  if (used > 0) yield Uint8List.sublistView(buffer, 0, used);
}

String _context(String id, String key, int size, int index) =>
    'book/1/$id/$key/$size/$frameSize/$index';

/// Authenticated streaming files, shared by the local recovery history and
/// the cloud transfer queue. A local snapshot never opens a network store.
class BookCache {
  BookCache(this.dir, this.crypt);
  final Directory dir;
  final FrameCipher crypt;

  File _upload(String id) => File('${dir.path}/send-$id');

  Future<Json> stage(String key, int size, Stream<List<int>> source) async {
    check(size > 0 && _contentKey.hasMatch(key));
    final id = token();
    final temp = _upload(id);
    await temp.create(exclusive: true);
    try {
      final out = await temp.open(mode: FileMode.write);
      late Digest ciphertextDigest;
      final encrypted = sha256.startChunkedConversion(
        ChunkedConversionSink<Digest>.withCallback(
          (values) => ciphertextDigest = values.single,
        ),
      );
      Stream<List<int>> encrypt() async* {
        var index = 0, written = 0;
        await for (final plain in _frames(source, math.min(frameSize, size))) {
          written += plain.length;
          checkStable(written <= size, '文件大小发生变化');
          final bytes = await crypt(
            _context(id, key, size, index++),
            plain,
            seal: true,
          );
          encrypted.add(bytes);
          await out.writeFrom(bytes);
          yield plain;
        }
        checkStable(written == size && size > 0, '文件大小发生变化');
      }

      try {
        final hash = await sha256.bind(encrypt()).first;
        checkStable(key.split('/').last == hash.toString(), '文件已变更，请重新同步');
        await out.flush();
      } finally {
        encrypted.close();
        await out.close();
      }
      final descriptor = {
        'version': 1,
        'id': id,
        'chunk': frameSize,
        'length': await temp.length(),
        'sha256': ciphertextDigest.toString(),
      };
      BookObject(key, size, descriptor);
      return descriptor;
    } catch (_) {
      await temp.delete();
      rethrow;
    }
  }

  Stream<List<int>> _decode(
    BookObject book,
    Stream<List<int>> source, {
    int start = 0,
    Future<void> Function(Uint8List)? saveFrame,
  }) async* {
    var i = start;
    await for (final bytes in _frames(
      source,
      math.min(book.length, book.stride),
    )) {
      final expected = math.min(frameSize, book.size - i * frameSize);
      check(
        i < book.count && bytes.length == expected + book.overhead,
        '原书传输不完整，重新打开可继续下载',
      );
      final plain = await crypt(
        _context(book.id, book.key, book.size, i),
        bytes,
      );
      check(plain.length == expected);
      await saveFrame?.call(bytes);
      yield plain;
      i++;
    }
    check(i == book.count, '原书下载中断，请重新打开以继续');
  }

  Stream<List<int>> stagedPlain(BookObject book) =>
      _decode(book, _upload(book.id).openRead());

  Future<void> discardUpload(String id) async {
    check(validId.hasMatch(id));
    final file = _upload(id);
    if (await file.exists()) await file.delete();
  }
}

class BookTransfer extends BookCache {
  BookTransfer(this.store, super.dir, super.crypt);
  final Store store;
  File _part(String id) => File('${dir.path}/read-$id.part');
  File _validator(String id) => File('${dir.path}/read-$id.etag');

  Future<void> publish(BookObject book) async {
    final source = _upload(book.id);
    check(
      await source.length() == book.length &&
          (await sha256.bind(source.openRead()).first).toString() ==
              book.digest,
      '上传缓存已损坏，已停止上传',
    );
    await store.putBook(book.name, source);
    return verify(book);
  }

  Future<void> verify(BookObject book) async {
    final response = await store.openBook(book.name, book.length);
    int received = 0;
    final digest = await sha256
        .bind(
          response.body.map((bytes) {
            received += bytes.length;
            check(received <= book.length, '云端文件超出预期大小');
            return bytes;
          }),
        )
        .first;
    check(
      received == book.length && digest.toString() == book.digest,
      '云端文件校验失败，已保留本地文件',
    );
  }

  // For a protected library retain authenticated cloud frames for resume.
  // At EOF stream them into a sealed local object, never a plaintext .part.
  Future<File> download(BookObject book, {BookProgress? progress}) async {
    final local = File('${dir.path}/read-${book.id}.anx-part');
    final protected = local.protectedContent;
    final temp = protected ? File('${local.path}.frames') : _part(book.id);
    final validator = _validator(book.id);
    for (final file in [temp, validator, if (protected) local]) {
      final type = await FileSystemEntity.type(file.path, followLinks: false);
      check(
        type == FileSystemEntityType.file ||
            type == FileSystemEntityType.notFound,
      );
    }
    final length = await temp.exists() ? await temp.length() : 0;
    String? tag;
    final limit = protected ? book.length : book.size;
    final stride = protected ? book.stride : frameSize;
    if (length > 0 &&
        length <= limit &&
        await validator.exists() &&
        await validator.length() <= 1024) {
      final saved = await validator.readAsString();
      if (strong(saved)) tag = saved;
    }
    final start = tag == null || length >= limit ? 0 : length ~/ stride;
    final BookResponse response;
    try {
      response = await store.openBook(
        book.name,
        book.length,
        offset: start * book.stride,
        tag: tag,
      );
    } on InvalidBookRange {
      if (await validator.exists()) await validator.delete();
      rethrow;
    }
    final completed = response.offset == 0 ? 0 : start;
    var written = completed * frameSize;
    final output = await temp.open(mode: FileMode.append);
    try {
      await output.truncate(completed * stride);
      await output.setPosition(completed * stride);
      if (completed == 0) {
        await validator.writeAsString(response.tag ?? '', flush: true);
      }
      progress?.call(written, book.size);
      await for (final plain in _decode(
        book,
        response.body,
        start: completed,
        saveFrame: protected
            ? (bytes) async {
                await output.writeFrom(bytes);
              }
            : null,
      )) {
        if (!protected) await output.writeFrom(plain);
        written += plain.length;
        progress?.call(written, book.size);
      }
      await output.flush();
    } finally {
      await output.close();
    }
    if (protected) {
      try {
        await local.storeContent(book.size, _decode(book, temp.openRead()));
      } finally {
        if (await temp.exists()) await temp.delete();
      }
    }
    final complete = protected ? local : temp;
    final hash = await sha256.bind(complete.openContent()).first;
    if (hash.toString() != book.contentHash) {
      await complete.delete();
      throw VaultFailure('文件摘要不匹配，已丢弃不完整的下载');
    }
    if (await validator.exists()) await validator.delete();
    return complete;
  }
}
