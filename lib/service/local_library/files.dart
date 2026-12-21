import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../vault/common.dart';
import '../vault/key.dart';
import '../vault/vault_cipher.dart';
import 'scratch.dart';

const _magic = 'ANXLIB01';
const _overhead = 24 + 16;
const _header = 20 + _overhead;
const _small = 256 * 1024;
const _large = 1024 * 1024;

void _require(bool valid) {
  if (!valid) throw const FormatException('本地书库文件不完整或无法验证。');
}

/// The public header contains format, original length, block size and a
/// per-object nonce. Authenticate it even on HEAD and for empty objects.
/// Each independently authenticated block also binds the header and index.
class LibraryObjects {
  LibraryObjects(this.root, this._books, this._covers);
  final Directory root;
  final VaultCipher _books, _covers;
  static LibraryObjects? current;

  static Future<T> isolated<T>(
    PasswordCipher? master,
    Future<T> Function(PasswordCipher?) action,
  ) {
    final objects = current;
    final base = objects?.root;
    if (master == null && base == null) return Isolate.run(() => action(null));
    return PasswordCipher.isolated(
      master,
      [
        if (objects != null) ...[objects._books, objects._covers],
      ],
      (cipher, keys) async {
        if (base != null) current = LibraryObjects(base, keys[0], keys[1]);
        try {
          return await action(cipher);
        } finally {
          current = null;
        }
      },
    );
  }

  String? name(File file) {
    final path = p.normalize(file.absolute.path);
    if (!p.isWithin(root.absolute.path, path)) return null;
    final parts = p.split(p.relative(path, from: root.absolute.path));
    if (parts.length == 2 && const {'file', 'cover'}.contains(parts.first)) {
      return parts.join('/');
    }
    if (parts.length == 3 &&
        parts.first == 'vault-v1' &&
        parts.last.endsWith('.anx-part')) {
      return parts.join('/');
    }
    if (parts.length == 2 &&
        (parts.first.startsWith('.anx-import-') ||
            parts.first.startsWith('.anx-transfer-') &&
                parts.last.startsWith('object-'))) {
      return parts.join('/');
    }
    return null;
  }

  VaultCipher _cipher(String name) =>
      name.startsWith('cover/') ? _covers : _books;
  Uint8List _context(String name, List<int> bytes) =>
      Uint8List.fromList([...utf8.encode('anx-library/1/$name\x00'), ...bytes]);

  static int _size(Uint8List header, int stored) {
    _require(
      header.length == _header &&
          same(header.sublist(0, 8), ascii.encode(_magic)),
    );
    final view = ByteData.sublistView(header);
    final size = view.getUint64(8);
    final block = view.getUint32(16);
    _require(
      size >= 0 &&
          size <= stored &&
          (block == _small || block == _large) &&
          stored == _header + size + ((size + block - 1) ~/ block) * _overhead,
    );
    return size;
  }

  Future<Uint8List> _readHeader(RandomAccessFile input, String name) async {
    final bytes = await input.read(_header);
    _size(bytes, await input.length());
    await _cipher(name).call(
      false,
      bytes.sublist(44),
      bytes.sublist(20, 44),
      _context(name, bytes.sublist(0, 20)),
    );
    return bytes;
  }

  Future<int> length(File file, String name) async {
    final input = await file.open();
    try {
      final header = await _readHeader(input, name);
      return ByteData.sublistView(header).getUint64(8);
    } finally {
      await input.close();
    }
  }

  Stream<List<int>> read(
    File file,
    String name, [
    int start = 0,
    int? end,
  ]) async* {
    final input = await file.open();
    try {
      final header = await _readHeader(input, name);
      final view = ByteData.sublistView(header);
      final size = view.getUint64(8);
      final block = view.getUint32(16);
      final stop = end ?? size;
      _require(start >= 0 && start <= stop && stop <= size);
      final first = start ~/ block;
      await input.setPosition(_header + first * (block + _overhead));
      for (var i = first; i * block < stop; i++) {
        final offset = i * block;
        final count = math.min(block, size - offset);
        final frame = await input.read(count + _overhead);
        _require(frame.length == count + _overhead);
        final plain = _cipher(name).transform(
          false,
          Uint8List.sublistView(frame, 24),
          Uint8List.sublistView(frame, 0, 24),
          _context(name, [...header, ...ascii.encode('/$i')]),
        );
        yield Uint8List.sublistView(
          plain,
          math.max(0, start - offset),
          math.min(count, stop - offset),
        );
      }
    } finally {
      await input.close();
    }
  }

  Future<void> write(
    File file,
    String name,
    int size,
    Stream<List<int>> data,
  ) async {
    final block = name.toLowerCase().endsWith('.pdf') ? _small : _large;
    final header = Uint8List(_header)..setAll(0, ascii.encode(_magic));
    ByteData.sublistView(header)
      ..setUint64(8, size)
      ..setUint32(16, block);
    final nonce = randomBytes(24);
    header.setAll(20, nonce);
    header.setAll(
      44,
      await _cipher(name)
          .call(true, const [], nonce, _context(name, header.sublist(0, 20))),
    );
    final output = await file.open(mode: FileMode.write);
    try {
      await output.writeFrom(header);
      var index = 0, total = 0, used = 0;
      final buffer = Uint8List(math.min(size, block));
      await for (final bytes in data) {
        _require(total + bytes.length <= size);
        for (var from = 0; from < bytes.length;) {
          final count = math.min(bytes.length - from, buffer.length - used);
          buffer.setRange(used, used + count, bytes, from);
          from += count;
          used += count;
          total += count;
          if (used == block || total == size) {
            final iv = randomBytes(24);
            final encrypted = await _cipher(name).call(
              true,
              Uint8List.sublistView(buffer, 0, used),
              iv,
              _context(name, [...header, ...ascii.encode('/${index++}')]),
            );
            await output.writeFrom(iv);
            await output.writeFrom(encrypted);
            used = 0;
          }
        }
      }
      _require(total == size);
      await output.flush();
    } finally {
      await output.close();
    }
  }

  void dispose() {
    if (identical(current, this)) current = null;
    _books.dispose();
    _covers.dispose();
  }
}

/// Only content APIs interpret encryption. Existence, modification stamps,
/// directory listings and deletion still operate on the physical file.
extension LibraryContent on File {
  String? get _name => LibraryObjects.current?.name(this);
  bool get protectedContent => _name != null;

  Future<int> contentLength() {
    final name = _name;
    return name == null ? length() : LibraryObjects.current!.length(this, name);
  }

  // Only for display metadata. All actual reads authenticate the header.
  int displayLengthSync() {
    if (!protectedContent) return lengthSync();
    final input = openSync();
    try {
      return LibraryObjects._size(input.readSync(_header), input.lengthSync());
    } finally {
      input.closeSync();
    }
  }

  Stream<List<int>> openContent([int start = 0, int? end]) {
    final name = _name;
    return name == null
        ? openRead(start, end)
        : LibraryObjects.current!.read(this, name, start, end);
  }

  Future<Uint8List> contentBytes([int? limit]) async {
    if (limit == null && !protectedContent) return readAsBytes();
    final out = BytesBuilder(copy: false);
    final end = limit == null ? null : math.min(limit, await contentLength());
    await for (final chunk in openContent(0, end)) {
      out.add(chunk);
    }
    return out.takeBytes();
  }

  Future<void> storeContent(int size, Stream<List<int>> data) async {
    final name = _name;
    if (name == null) {
      await data.pipe(openWrite());
      return;
    }
    final temp = File('$path.${token()}.writing');
    await temp.create(exclusive: true);
    try {
      await LibraryObjects.current!.write(temp, name, size, data);
      await temp.rename(path);
    } finally {
      if (await temp.exists()) await temp.delete();
    }
  }

  /// Content-Length isn't always available for chunked and decoded replies.
  Future<void> storeStream(Stream<List<int>> data, {int? length}) async {
    if (!protectedContent) return data.pipe(openWrite());
    if (length != null && length >= 0) return storeContent(length, data);
    final buffer = await SealedScratch.create(parent);
    try {
      await for (final bytes in data) {
        buffer.writeFromSync(bytes);
      }
      buffer.closeSync();
      await storeContent(buffer.length, buffer.asStream());
    } finally {
      buffer.dispose();
    }
  }

  Future<void> storeBytes(List<int> bytes) async {
    if (!protectedContent) {
      await writeAsBytes(bytes, flush: true);
    } else {
      await storeContent(bytes.length, Stream.value(bytes));
    }
  }

  Future<File> copyContent(File target) async {
    if (!protectedContent && !target.protectedContent) return copy(target.path);
    await target.storeContent(await contentLength(), openContent());
    return target;
  }

  Future<File> moveContent(File target) async {
    if (!protectedContent && !target.protectedContent) {
      return rename(target.path);
    }
    await copyContent(target);
    await delete();
    return target;
  }
}
