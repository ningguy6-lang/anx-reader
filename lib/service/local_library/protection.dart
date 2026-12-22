import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../../utils/get_path/databases_path.dart';
import '../../utils/get_path/get_base_path.dart';
import '../vault/key.dart';
import '../vault/transport.dart';
import '../vault/vault.dart';
import '../vault/vault_cipher.dart';
import 'database.dart';
import 'files.dart';

/// A pending switch always runs before the first database connection. The
/// authenticated commit phase makes each rename recoverable after a restart.
enum LibraryMode {
  plain,
  enable,
  commitEnable,
  protected,
  disable,
  commitDisable;

  bool get pending => this != plain && this != protected;
  bool get target =>
      this == enable || this == commitEnable || this == protected;
  bool get committing => this == commitEnable || this == commitDisable;
}

typedef MigrationStatus = void Function(String label, int done, int total);

class LibraryProtection {
  LibraryProtection(this.root, this.database);
  final Directory root;
  final File database;
  static LibraryProtection? device;

  static Future<LibraryProtection> prepare() async {
    final library = LibraryProtection(
      await getAnxDocumentDir(),
      File(p.join(await getAnxDataBasesPath(), 'app_database.db')),
    );
    await library.load();
    return device = library;
  }

  File get _marker => File(p.join(root.path, 'library-key.v1'));
  String? _id;
  String? _proof;
  List<String> _branchHints = const [];
  List<int>? _commitDigest;
  LibraryMode _mode = LibraryMode.plain;
  LibraryMode get mode => _mode;
  bool get configured => _id != null;
  bool get requiresUnlock => mode != LibraryMode.plain;
  bool get encrypted =>
      mode == LibraryMode.protected || mode == LibraryMode.disable;

  VaultCipher? _databaseKey;
  LibraryObjects? _objects;
  VaultCipher? get databaseKey => _databaseKey;
  static const _invalid = '本地书库状态异常，已停止打开。请保留书库文件和密钥记录。';

  Future<void> load() async {
    final type = await FileSystemEntity.type(_marker.path, followLinks: false);
    if (type == FileSystemEntityType.notFound) return;
    check(
      type == FileSystemEntityType.file && await _marker.length() < 4096,
      _invalid,
    );
    final data =
        jsonDecode(await _marker.readAsString()) as Map<String, dynamic>;
    check(
      data['version'] == 1 && validId.hasMatch(data['id'] as String),
      _invalid,
    );
    _id = data['id'];
    _mode = LibraryMode.values.byName(data['mode']);
    _proof = data['proof'] as String;
    final metadataLength =
        base64.decode(_proof!).length - (mode.committing ? 124 : 92);
    check(metadataLength >= 0 && metadataLength <= 128, _invalid);
  }

  /// Never let a platform driver repair or replace a sealed database when
  /// its marker is missing or unreadable.
  Future<void> checkPlainDatabase() async {
    if (!await _exists(database) || await database.length() == 0) {
      check(!configured, _invalid);
      return;
    }
    final file = await database.open();
    try {
      check(
        same(await file.read(16), ascii.encode('SQLite format 3\x00')),
        _invalid,
      );
    } finally {
      await file.close();
    }
  }

  String _context(String id, LibraryMode mode) =>
      'library-key/1/$id/${mode.name}';

  Future<void> verify(PasswordCipher cipher) async {
    check(configured, '请先设置书库主密码。');
    final List<int> plain;
    try {
      plain = await vaultFrame(
        cipher.openMarker,
        _context(_id!, mode),
        base64.decode(_proof!),
      );
    } on VaultUnlockFailure catch (e) {
      throw e.at('本机书库密钥记录', '请核对这台设备的书库主密码，并保留本机书库文件。');
    }
    final offset = mode.committing ? 64 : 32;
    check(
      plain.length >= offset &&
          same(plain.sublist(0, 32), sha256.convert(utf8.encode(_id!)).bytes),
      _invalid,
    );
    final hints = plain.length == offset
        ? const <String>[]
        : List<String>.from(
            jsonDecode(utf8.decode(plain.sublist(offset))) as List,
          );
    await cipher.prepareBranches(hints);
    _branchHints = hints;
    _commitDigest = mode.committing ? plain.sublist(32, offset) : null;
  }

  // The marker holds only a public identifier, a state and an authenticated
  // challenge with the Argon2 salt. Never put unlock keys in preferences.
  Future<void> _record(
    PasswordCipher cipher,
    LibraryMode next, {
    Digest? receipt,
    List<String>? branchHints,
  }) async {
    check(next.committing == (receipt != null), _invalid);
    final id = _id ?? token();
    final hints = branchHints ?? _branchHints;
    final proof = base64.encode(
      await vaultFrame(cipher.call, _context(id, next), [
        ...sha256.convert(utf8.encode(id)).bytes,
        ...?receipt?.bytes,
        if (hints.isNotEmpty) ...utf8.encode(jsonEncode(hints)),
      ], seal: true),
    );
    final temp = File('${_marker.path}.${token()}.tmp');
    await temp.create(exclusive: true);
    try {
      final value = jsonEncode({
        'version': 1,
        'id': id,
        'mode': next.name,
        'proof': proof,
      });
      await temp.writeAsString(value, flush: true);
      check(await temp.readAsString() == value, _invalid);
      await temp.rename(_marker.path);
      _id = id;
      _mode = next;
      _proof = proof;
      _branchHints = hints;
      _commitDigest = receipt?.bytes;
    } finally {
      if (await temp.exists()) await temp.delete();
    }
  }

  Future<void> bind(PasswordCipher cipher) async {
    if (configured) {
      await verify(cipher);
      if (mode.committing ||
          cipher.verifiedBranches.every(_branchHints.contains)) {
        return;
      }
    } else {
      check(!await _marker.exists(), _invalid);
    }
    final hints = {
      ...cipher.verifiedBranches,
      ..._branchHints,
    }.take(PasswordCipher.maxBranchHints).toList();
    await _record(cipher, mode, branchHints: hints);
  }

  Future<void> request(PasswordCipher cipher, bool protect) async {
    await verify(cipher);
    check(!mode.committing, _invalid);
    if (protect == mode.target) return;
    if (mode.pending) {
      await _discardStage();
      await _record(
        cipher,
        protect ? LibraryMode.protected : LibraryMode.plain,
      );
      return;
    }
    checkCipherAvailable();
    check(await database.exists() && await database.length() > 0, _invalid);
    await _record(cipher, protect ? LibraryMode.enable : LibraryMode.disable);
  }

  /// Disable access on failed unlock or interrupted migration. Never create a
  /// new empty database in place of a protected one.
  Future<void> open(PasswordCipher cipher, {MigrationStatus? status}) async {
    await verify(cipher);
    if (!requiresUnlock) return;
    final objects = LibraryObjects(
      root,
      cipher.forLibrary(LibraryPurpose.books),
      cipher.forLibrary(LibraryPurpose.covers),
    );
    final db = cipher.forLibrary(LibraryPurpose.database);
    try {
      if (mode.pending) {
        final protect = mode.target;
        if (!mode.committing) {
          try {
            final receipt = await _stage(objects, db, protect, status);
            await _record(
              cipher,
              protect ? LibraryMode.commitEnable : LibraryMode.commitDisable,
              receipt: receipt,
            );
          } catch (_) {
            if (!mode.committing) await _discardStage();
            rethrow;
          }
        } else {
          status?.call('正在校验上次迁移的副本', 0, 0);
          await _verifyResume(objects, protect);
        }
        await _commit(status);
        await _record(
          cipher,
          protect ? LibraryMode.protected : LibraryMode.plain,
        );
      }
      if (encrypted) {
        check(await database.exists() && await database.length() > 0, _invalid);
        close();
        LibraryObjects.current = _objects = objects;
        _databaseKey = db;
      }
    } finally {
      if (!identical(_databaseKey, db)) {
        db.dispose();
        objects.dispose();
      }
    }
  }

  void close() {
    _databaseKey?.dispose();
    _databaseKey = null;
    _objects?.dispose();
    _objects = null;
  }

  List<FileSystemEntity> get _targets => [
    Directory(p.join(root.path, 'file')),
    Directory(p.join(root.path, 'cover')),
    database,
  ];
  FileSystemEntity _sibling(FileSystemEntity original, String suffix) {
    final path = '${original.path}.anx-$_id.$suffix';
    return original is Directory ? Directory(path) : File(path);
  }

  Future<bool> _exists(FileSystemEntity f) async {
    final type = await FileSystemEntity.type(f.path, followLinks: false);
    if (type == FileSystemEntityType.notFound) return false;
    check(
      type ==
          (f is Directory
              ? FileSystemEntityType.directory
              : FileSystemEntityType.file),
      _invalid,
    );
    return true;
  }

  Future<void> _discardStage() async {
    for (final target in _targets) {
      check(!await _exists(_sibling(target, 'old')), _invalid);
      final stage = _sibling(target, 'new');
      if (await _exists(stage)) {
        await stage.delete(recursive: stage is Directory);
      }
    }
  }

  Future<Digest> _stage(
    LibraryObjects objects,
    VaultCipher key,
    bool protect,
    MigrationStatus? status,
  ) async {
    await _discardStage();
    final hashes = SplayTreeMap<String, String>();
    final sources = <File>[];
    final targets = _targets;
    for (final folder in targets.whereType<Directory>()) {
      check(await _exists(folder), _invalid);
      await for (final entry in folder.list(followLinks: false)) {
        check(entry is File, '书库目录中有链接或子目录，未更改原书。');
        sources.add(entry as File);
      }
    }
    check(await _exists(database), _invalid);
    status?.call('正在校验数据库', 0, sources.length + 1);
    final bytes = key.copyForDevice();
    try {
      await exportLibraryDatabase(
        database.path,
        _sibling(database, 'new').path,
        bytes,
        protect,
      );
    } finally {
      bytes.fillRange(0, bytes.length, 0);
    }
    hashes['db'] =
        (await sha256
                .bind((_sibling(database, 'new') as File).openRead())
                .first)
            .toString();
    for (final folder in targets.whereType<Directory>()) {
      await (_sibling(folder, 'new') as Directory).create();
    }
    var done = 1;
    for (final file in sources) {
      status?.call(
        protect ? '正在加密原书和封面' : '正在解密原书和封面',
        done++,
        sources.length + 1,
      );
      final name = objects.name(file);
      if (name == null) throw VaultFailure(_invalid);
      final destination = File(
        p.join(_sibling(file.parent, 'new').path, p.basename(file.path)),
      );
      if (protect) {
        await objects.write(
          destination,
          name,
          await file.length(),
          file.openRead(),
        );
      } else {
        final out = await destination.open(mode: FileMode.write);
        try {
          await for (final bytes in objects.read(file, name)) {
            await out.writeFrom(bytes);
          }
          await out.flush();
        } finally {
          await out.close();
        }
      }
      final plain = protect ? file : destination;
      final sealed = protect ? destination : file;
      final digest = await sha256.bind(plain.openRead()).first;
      check(
        digest == await sha256.bind(objects.read(sealed, name)).first,
        '文件校验失败，保留原书库。',
      );
      hashes[name] = digest.toString();
    }
    return sha256.convert(utf8.encode(jsonEncode(hashes)));
  }

  /// A process may have stopped after any individual rename. Authenticate
  /// the complete intended result before touching either generation again.
  Future<void> _verifyResume(LibraryObjects objects, bool protect) async {
    final hashes = SplayTreeMap<String, String>();
    for (final target in _targets) {
      final tmp = _sibling(target, 'new');
      final staged = await _exists(tmp) ? tmp : target;
      check(await _exists(staged), _invalid);
      if (staged is Directory) {
        await for (final file in staged.list(followLinks: false)) {
          if (file is! File) throw VaultFailure(_invalid);
          final name = '${p.basename(target.path)}/${p.basename(file.path)}';
          final content = protect ? objects.read(file, name) : file.openRead();
          hashes[name] = (await sha256.bind(content).first).toString();
        }
      } else {
        hashes['db'] = (await sha256.bind((staged as File).openRead()).first)
            .toString();
      }
    }
    check(
      same(
        sha256.convert(utf8.encode(jsonEncode(hashes))).bytes,
        _commitDigest!,
      ),
      _invalid,
    );
  }

  /// Resume files from earlier versions could contain part of an original.
  /// These are disposable, unlike the upload journal and its pending objects.
  Future<void> _discardDownloadCache() async {
    final vault = Directory(p.join(root.path, 'vault-v1'));
    if (!await _exists(vault)) return;
    final journal = RegExp(r'^[a-f0-9]{64}$');
    final download = RegExp(
      r'^(read-[\w-]{24}\.(part|etag|anx-part(\.frames)?)|(recover|old)-[\w-]{24}\.anx-part)$',
    );
    await for (final dir in vault.list(followLinks: false)) {
      if (dir is! Directory || !journal.hasMatch(p.basename(dir.path))) {
        continue;
      }
      await for (final file in dir.list(followLinks: false)) {
        if (file is File && download.hasMatch(p.basename(file.path))) {
          await file.delete();
        }
      }
    }
  }

  Future<void> _commit(MigrationStatus? status) async {
    // All staging files were verified before the commit marker was written.
    // An interruption can occur between any two renames, including cleanup.
    var done = 0;
    status?.call('正在切换书库', done, _targets.length);
    for (final target in _targets) {
      final stage = _sibling(target, 'new');
      final old = _sibling(target, 'old');
      if (await _exists(stage)) {
        if (!await _exists(old)) {
          check(await _exists(target), _invalid);
          await target.rename(old.path);
        }
        check(!await _exists(target), _invalid);
        await stage.rename(target.path);
      }
      check(await _exists(target), _invalid);
      status?.call('正在切换书库', ++done, _targets.length);
    }
    await _discardDownloadCache();
    for (final target in _targets) {
      final old = _sibling(target, 'old');
      if (await _exists(old)) await old.delete(recursive: old is Directory);
    }
  }
}
