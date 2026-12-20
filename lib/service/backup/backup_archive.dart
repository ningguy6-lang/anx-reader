import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:path/path.dart' as p;

import '../book_cover.dart';
import '../vault/book_object.dart';
import '../vault/key.dart';
import '../vault/library.dart';
import '../vault/transport.dart';
import '../vault/vault.dart';

const _magic = 'ANXBAK01';
const _manifest = 'library.json';
const legacyDatabase = 'databases/app_database.db';
const _maxCatalog = 128 * 1024 * 1024;
const _invalid = '备份文件不完整、已损坏或格式不受支持';
const _headerLength = 8 + 8 + 24;

Future<bool> encryptedBackup(File file) async {
  final input = await file.open();
  try {
    final bytes = await input.read(8);
    if (same(bytes, ascii.encode(_magic))) return true;
    check(
      bytes.length == 8 && same(bytes.sublist(0, 4), [80, 75, 3, 4]),
      _invalid,
    );
    return false;
  } finally {
    await input.close();
  }
}

// Only the version, original byte count and a random archive ID are public.
// Every frame authenticates the header and its position, including the tail.
Future<void> _transform(
  File source,
  File destination,
  String password,
  bool seal,
) async {
  final input = await source.open();
  try {
    final length = await input.length();
    final header = seal
        ? (Uint8List(_headerLength)
            ..setAll(0, ascii.encode(_magic))
            ..setAll(16, randomBytes(24)))
        : await input.read(_headerLength);
    if (seal) ByteData.sublistView(header).setUint64(8, length);
    check(
      header.length == _headerLength &&
          same(header.sublist(0, 8), ascii.encode(_magic)),
      _invalid,
    );
    final size = ByteData.sublistView(header).getUint64(8);
    const overhead = 60; // nonce + version/salt + Poly1305 tag
    final count = (size + frameSize - 1) ~/ frameSize;
    check(
      size > 0 &&
          size <= length &&
          (seal || length == _headerLength + size + count * overhead),
      _invalid,
    );
    final context = 'backup/1/${base64Url.encode(header)}';
    final cipher = PasswordCipher(password);
    final output = await destination.open(mode: FileMode.write);
    try {
      if (seal) await output.writeFrom(header);
      for (var i = 0; i < count; i++) {
        final plain = math.min(size - i * frameSize, frameSize);
        final n = plain + (seal ? 0 : overhead);
        final data = await input.read(n);
        check(data.length == n, _invalid);
        final result = await vaultFrame(
          cipher.call,
          '$context/$i',
          data,
          seal: seal,
        );
        if (i == 0) cipher.forgetPassword();
        check(result.length == plain + (seal ? overhead : 0), _invalid);
        await output.writeFrom(result);
      }
      check(await input.position() == await input.length(), _invalid);
      await output.flush();
    } finally {
      cipher.dispose();
      await output.close();
    }
  } finally {
    await input.close();
  }
}

Future<File> packBackup(
  Directory work,
  Json catalog,
  Map<String, File> entries,
  String? password,
) => Isolate.run(() async {
  final zip = File(p.join(work.path, 'library.zip'));
  final bytes = utf8.encode(jsonEncode(catalog));
  check(bytes.length <= _maxCatalog, '书库目录过大');
  final encoder = ZipFileEncoder()
    ..create(zip.path, level: ZipFileEncoder.store);
  try {
    encoder.addArchiveFile(ArchiveFile.bytes(_manifest, bytes));
    for (final e in entries.entries) {
      check(
        FileSystemEntity.typeSync(e.value.path, followLinks: false) ==
            FileSystemEntityType.file,
        '备份文件已变更',
      );
      encoder.addFileSync(e.value, e.key);
    }
  } finally {
    await encoder.close();
  }
  if (password == null) return zip;
  final encrypted = File(p.join(work.path, 'library.anxbackup'));
  await _transform(zip, encrypted, password, true);
  await zip.delete();
  return encrypted;
});

typedef Unpacked = ({Json? catalog, Map<String, File> entries});

// Archive paths are lookup keys only. Never extract a directory tree or use
// archive metadata as a local destination, including for old v3 ZIPs.
Future<Unpacked> unpackBackup(File source, Directory work, String? password) =>
    Isolate.run(() async {
      final encrypted = await encryptedBackup(source);
      check(encrypted == (password != null), '请检查备份文件和加密密码');
      final zip = encrypted ? File(p.join(work.path, 'decoded.zip')) : source;
      if (encrypted) await _transform(source, zip, password!, false);
      final input = InputFileStream(zip.path);
      try {
        final entries = <String, File>{};
        final files = <String, ZipFile>{};
        var expanded = 0;
        final maxBytes = math.max(1024 * 1024 * 1024, zip.lengthSync() * 100);
        for (final h in ZipDirectory().headers(input, verify: true)) {
          final name = h.filename;
          check(
            !name.startsWith('/') &&
                !name.contains('\\') &&
                !name.contains(':') &&
                !name.contains('\x00') &&
                !name.split('/').contains('..') &&
                (h.externalFileAttributes >> 16 & 0xf000) != 0xa000,
            _invalid,
          );
          if (name.endsWith('/')) continue;
          if (name != _manifest &&
              name != legacyDatabase &&
              !name.startsWith('file/') &&
              !name.startsWith('cover/')) {
            continue;
          }
          final z = h.file!;
          check(
            files.length < 100000 &&
                !files.containsKey(name) &&
                z.uncompressedSize >= 0 &&
                z.uncompressedSize <= maxBytes - expanded &&
                z.flags & 1 == 0 &&
                (z.compressionMethod == CompressionType.none ||
                    z.compressionMethod == CompressionType.deflate),
            _invalid,
          );
          expanded += z.uncompressedSize;
          files[name] = z
            ..verify = true
            ..throwOnError = true;
        }
        check(
          files.containsKey(_manifest) != files.containsKey(legacyDatabase),
          _invalid,
        );
        final legacy = files.containsKey(legacyDatabase);
        for (final e in files.entries) {
          final name = e.key;
          final z = e.value;
          if (name == _manifest || name == legacyDatabase) {
            check(
              z.uncompressedSize > 0 &&
                  z.uncompressedSize <=
                      (legacy ? 1024 * 1024 * 1024 : _maxCatalog),
              _invalid,
            );
          } else {
            final parts = name.split('/');
            check(parts.length == 2 && parts.last.isNotEmpty, _invalid);
            if (parts.first == 'file') {
              if (legacy &&
                  !bookFormats.contains(p.extension(name).toLowerCase())) {
                continue;
              }
              bookFile(work, name);
            } else {
              if (!{
                ...coverFormats,
                '.octet-stream',
              }.contains(p.extension(name).toLowerCase())) {
                check(legacy, _invalid);
                continue;
              }
            }
          }
          final out = File(
            p.join(work.path, '${token()}${p.extension(name).toLowerCase()}'),
          );
          final stream = OutputFileStream(out.path);
          try {
            z.decompress(stream);
          } finally {
            stream.closeSync();
          }
          check(out.lengthSync() == z.uncompressedSize, _invalid);
          entries[name] = out;
        }
        final manifest = entries.remove(_manifest);
        return (
          catalog: manifest == null
              ? null
              : jsonDecode(await manifest.readAsString()) as Json,
          entries: entries,
        );
      } finally {
        await input.close();
        if (encrypted) await zip.delete();
      }
    });
