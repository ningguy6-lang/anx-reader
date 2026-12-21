import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:path/path.dart' as p;

import '../book_cover.dart';
import '../local_library/files.dart';
import '../vault/book_object.dart';
import '../vault/key.dart';
import '../vault/library.dart';
import '../vault/transport.dart';
import '../vault/vault.dart';
import '../local_library/scratch.dart';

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
  File archive,
  SealedScratch zip,
  PasswordCipher cipher,
  bool seal,
) async {
  final file = await archive.open(mode: seal ? FileMode.write : FileMode.read);
  try {
    if (seal) zip.open();
    final length = seal ? zip.length : await file.length();
    final header = seal
        ? (Uint8List(_headerLength)
            ..setAll(0, ascii.encode(_magic))
            ..setAll(16, randomBytes(24)))
        : await file.read(_headerLength);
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
    if (seal) await file.writeFrom(header);
    for (var i = 0; i < count; i++) {
      final plain = math.min(size - i * frameSize, frameSize);
      final n = plain + (seal ? 0 : overhead);
      final data = seal ? Uint8List(n) : await file.read(n);
      check((seal ? zip.readInto(data) : data.length) == n, _invalid);
      final result = await vaultFrame(
        cipher.call,
        '$context/$i',
        data,
        seal: seal,
      );
      if (i == 0) cipher.forgetPassword();
      check(result.length == plain + (seal ? overhead : 0), _invalid);
      if (seal) {
        await file.writeFrom(result);
      } else {
        zip.writeFromSync(result);
      }
    }
    if (seal) {
      check(zip.position == zip.length, _invalid);
      await file.flush();
    } else {
      check(await file.position() == await file.length(), _invalid);
    }
    zip.closeSync();
  } finally {
    await file.close();
  }
}

Future<void> _addEntry(
  ZipFileEncoder encoder,
  Directory work,
  String name,
  File file,
) async {
  check(
    FileSystemEntity.typeSync(file.path, followLinks: false) ==
        FileSystemEntityType.file,
    '备份文件已变更',
  );
  if (!file.protectedContent) {
    encoder.addFileSync(file, name);
    return;
  }
  final entry = await SealedScratch.create(work);
  try {
    await for (final chunk in file.openContent()) {
      entry.writeFromSync(chunk);
    }
    entry.closeSync();
    final input = InputFileStream.withFileHandle(entry..open());
    try {
      encoder.addArchiveFile(ArchiveFile.stream(name, input));
    } finally {
      input.closeSync();
    }
  } finally {
    entry.dispose();
  }
}

Future<File> packBackup(
  Directory work,
  Json catalog,
  Map<String, File> entries, {
  required PasswordCipher? master,
}) => LibraryObjects.isolated(master, (shared) async {
  final zip = File(p.join(work.path, 'library.zip'));
  final bytes = utf8.encode(jsonEncode(catalog));
  check(bytes.length <= _maxCatalog, '书库目录过大');
  final scratch = shared != null ? await SealedScratch.create(work) : null;
  try {
    final output = scratch == null
        ? OutputFileStream(zip.path)
        : OutputFileStream.withFileHandle(scratch);
    final encoder = ZipFileEncoder()
      ..createWithStream(output, level: ZipFileEncoder.store);
    try {
      encoder.addArchiveFile(ArchiveFile.bytes(_manifest, bytes));
      for (final e in entries.entries) {
        await _addEntry(encoder, work, e.key, e.value);
      }
    } finally {
      await encoder.close();
    }
    if (scratch == null) return zip;
    final archive = File(p.join(work.path, 'library.anxbackup'));
    await _transform(archive, scratch, shared!, true);
    return archive;
  } finally {
    scratch?.dispose();
  }
});

typedef Unpacked = ({Json? catalog, Map<String, File> entries});

Future<void> _extract(ZipFile z, Directory work, File out) async {
  final entry = out.protectedContent ? await SealedScratch.create(work) : null;
  try {
    final stream = entry == null
        ? OutputFileStream(out.path)
        : OutputFileStream.withFileHandle(entry);
    try {
      z.decompress(stream);
    } finally {
      stream.closeSync();
    }
    check((entry?.length ?? out.lengthSync()) == z.uncompressedSize, _invalid);
    if (entry != null) await out.storeContent(entry.length, entry.asStream());
  } finally {
    entry?.dispose();
  }
}

// Archive paths are lookup keys only. Never extract a directory tree or use
// archive metadata as a local destination, including for old v3 ZIPs.
Future<Unpacked> unpackBackup(
  File source,
  Directory work,
  String? password, {
  PasswordCipher? master,
}) => LibraryObjects.isolated(master, (shared) async {
  final encrypted = await encryptedBackup(source);
  check(encrypted == (password != null || shared != null), '请检查备份文件和书库主密码');
  final zip = encrypted ? await SealedScratch.create(work) : null;
  try {
    if (zip != null) {
      final cipher = shared ?? PasswordCipher(password!);
      try {
        await _transform(source, zip, cipher, false);
      } finally {
        if (shared == null) cipher.dispose();
      }
    }
    final input = zip == null
        ? InputFileStream(source.path)
        : InputFileStream.withFileHandle(zip..open());
    try {
      final entries = <String, File>{};
      final files = <String, ZipFile>{};
      var expanded = 0;
      final maxBytes = math.max(
        1024 * 1024 * 1024,
        (zip?.length ?? source.lengthSync()) * 100,
      );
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
        // Only a legacy SQLite import needs a path readable by SQLite.
        final prefix = name == legacyDatabase ? 'legacy-' : 'object-';
        final out = File(
          p.join(
            work.path,
            '$prefix${token()}${p.extension(name).toLowerCase()}',
          ),
        );
        await _extract(z, work, out);
        entries[name] = out;
      }
      final manifest = entries.remove(_manifest);
      return (
        catalog: manifest == null
            ? null
            : jsonDecode(utf8.decode(await manifest.contentBytes())) as Json,
        entries: entries,
      );
    } finally {
      await input.close();
    }
  } finally {
    zip?.dispose();
  }
});
