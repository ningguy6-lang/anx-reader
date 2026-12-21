import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:path/path.dart' as p;

import '../vault/common.dart';
import '../vault/vault_cipher.dart';

/// Seekable scratch storage for ZIP and length-unknown streams. Spool
/// authenticated blocks under a disposable per-file key. Neither that key
/// nor a plaintext working copy is persisted.
class SealedScratch extends AbstractFileHandle {
  SealedScratch._(this._file, this._key)
    : _handle = _file.openSync(mode: FileMode.write);

  static const blockSize = 1024 * 1024;
  static const _overhead = 24 + 16;
  final File _file;
  final VaultCipher _key;
  RandomAccessFile? _handle;
  bool _writing = true;
  int _length = 0, _position = 0, _index = -1, _used = 0;
  Uint8List _buffer = Uint8List(blockSize);

  static Future<SealedScratch> create(Directory dir) async {
    final file = File(p.join(dir.path, '${token()}.scratch'));
    final key = await VaultCipher.temporary();
    try {
      await file.create(exclusive: true);
      return SealedScratch._(file, key);
    } catch (_) {
      key.dispose();
      rethrow;
    }
  }

  @override
  int get position => _position;
  @override
  set position(int value) {
    if (_writing || value < 0 || value > _length) {
      throw const FormatException('备份文件位置无效');
    }
    _position = value;
  }

  @override
  int get length => _length;
  @override
  bool get isOpen => _handle != null;

  @override
  void writeFromSync(List<int> buffer, [int start = 0, int? end]) {
    if (!_writing || !isOpen) throw StateError('备份文件不可写');
    final limit = end ?? buffer.length;
    while (start < limit) {
      final count = math.min(limit - start, blockSize - _used);
      _buffer.setRange(_used, _used + count, buffer, start);
      _length += count;
      _position += count;
      _used += count;
      start += count;
      if (_used == blockSize) _flush();
    }
  }

  Uint8List _context(int index) => ascii.encode('anx-spool/1/$index');

  void _flush() {
    if (_used == 0) return;
    final nonce = randomBytes(24);
    final frame = _key.transform(
      true,
      Uint8List.sublistView(_buffer, 0, _used),
      nonce,
      _context((_length - _used) ~/ blockSize),
    );
    _handle!
      ..writeFromSync(nonce)
      ..writeFromSync(frame);
    _used = 0;
  }

  @override
  bool open({FileAccess mode = FileAccess.read}) {
    if (mode != FileAccess.read || _writing) return false;
    if (!isOpen) {
      _handle = _file.openSync();
      _position = 0;
    }
    return true;
  }

  @override
  int readInto(Uint8List buffer, [int? length]) {
    if (_writing || !isOpen) throw StateError('备份文件不可读');
    final size = math.min(length ?? buffer.length, _length - _position);
    var copied = 0;
    while (copied < size) {
      final index = _position ~/ blockSize;
      if (_index != index) {
        final count = math.min(blockSize, _length - index * blockSize);
        final input = _handle!
          ..setPositionSync(index * (blockSize + _overhead));
        final frame = input.readSync(count + _overhead);
        check(frame.length == count + _overhead, '临时备份不完整');
        _buffer = _key.transform(
          false,
          Uint8List.sublistView(frame, 24),
          frame.sublist(0, 24),
          _context(index),
        );
        _index = index;
      }
      final from = _position % blockSize;
      final count = math.min(size - copied, _buffer.length - from);
      buffer.setRange(copied, copied + count, _buffer, from);
      copied += count;
      _position += count;
    }
    return copied;
  }

  Stream<List<int>> asStream() async* {
    open();
    while (position < length) {
      final data = Uint8List(math.min(blockSize, length - position));
      readInto(data);
      yield data;
    }
  }

  @override
  Future<void> close() async => closeSync();

  @override
  void closeSync() {
    if (!isOpen) return;
    try {
      if (_writing) _flush();
    } finally {
      _writing = false;
      _handle!.closeSync();
      _handle = null;
    }
  }

  void dispose() {
    try {
      _handle?.closeSync();
      _handle = null;
    } finally {
      _key.dispose();
      _buffer.fillRange(0, _buffer.length, 0);
      if (_file.existsSync()) _file.deleteSync();
    }
  }
}
