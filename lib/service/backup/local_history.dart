part of 'local_backup.dart';

typedef LocalVersion = ({String id, DateTime at, BackupInfo info});
typedef LocalResult = ({bool created, int skipped});
typedef LocalSource = Future<LocalBackup> Function();

class _LocalPoint {
  _LocalPoint(this.file, this.id, this.data);
  final File file;
  final String id;
  final Json data;
  Json get catalog => data['catalog'];
  Json get blobs => data['blobs'];
  DateTime get at => DateTime.fromMillisecondsSinceEpoch(data['at']);
  LocalVersion get version => (
    id: id,
    at: at,
    info: (
      books: _rows(catalog, 'books').length,
      skipped: catalog['skipped'] as int,
      notes: _rows(catalog, 'notes').length,
      folders: _rows(catalog, 'folders').length,
      bytes: data['bytes'] as int,
    ),
  );
}

/// App-private recovery points. The master key opens these offline too.
class LocalHistory {
  LocalHistory(
    this.source,
    this.store, {
    this.clock = DateTime.now,
    required this.master,
  });
  final LocalSource source;
  final DeviceStore store;
  final VaultCipher Function() master;
  final DateTime Function() clock;
  static const _prefix = 'point-';
  static const _limit = 128 * 1024 * 1024;
  static const _missing = '本机自动备份密钥不可用，请解锁设备后重试。已有备份未更改。';
  static const _broken = '本地版本校验失败，未更改书库，请尝试其他版本。';
  static final _busy = <String>{};
  // Never try to read or prune older recovery points with the fresh Mac key.
  Directory _folder(LocalBackup b) {
    final folder = Platform.isMacOS && store is SystemDeviceStore
        ? 'local-history-mac-v3'
        : 'local-history-v1';
    return Directory(p.join(b.root.path, folder));
  }

  /// Bind an existing device archive only after authenticating every point.
  /// A new archive uses the history subkey directly, with an empty proof.
  Future<VaultCipher> _historyCipher(Directory dir, List<File> points) async {
    const context = 'local-history/1/key';
    final key = master();
    final record = File(p.join(dir.path, 'library-key.v1'));
    VaultCipher? old;
    try {
      if (await record.exists()) {
        check(await record.length() <= 72, _broken);
        final bytes = await vaultFrame(
          key.call,
          context,
          await record.readAsBytes(),
        );
        try {
          if (bytes.isEmpty) return key.copy();
          check(bytes.length == 32, _broken);
          return await VaultCipher.create(bytes as Uint8List);
        } finally {
          bytes.fillRange(0, bytes.length, 0);
        }
      }
      final saved = points.isEmpty ? null : await store.read();
      check(saved != null || points.isEmpty, _missing);
      final bytes = saved == null ? Uint8List(0) : base64.decode(saved);
      final tmp = File('${record.path}.${token()}.tmp');
      try {
        if (points.isNotEmpty) {
          old = await VaultCipher.create(bytes);
          for (final point in points) {
            check(await point.length() <= _limit + 40, _broken);
            final id = p.basename(point.path).substring(_prefix.length);
            await vaultFrame(
              old.call,
              'local-history/1/$id',
              await point.readAsBytes(),
            );
          }
        }
        await tmp.writeAsBytes(
          await vaultFrame(key.call, context, bytes, seal: true),
          flush: true,
        );
        final verified = await vaultFrame(
          key.call,
          context,
          await tmp.readAsBytes(),
        );
        try {
          check(same(verified, bytes), _broken);
        } finally {
          verified.fillRange(0, verified.length, 0);
        }
        await tmp.rename(record.path);
        if (old != null) await store.delete();
        return (old ?? key).copy();
      } finally {
        bytes.fillRange(0, bytes.length, 0);
        if (await tmp.exists()) await tmp.delete();
      }
    } finally {
      old?.dispose();
      key.dispose();
    }
  }

  Future<T> _use<T>(
    Future<T> Function(LocalBackup, Directory, VaultCipher, List<_LocalPoint>)
    action, {
    bool create = false,
    T Function()? ifEmpty,
  }) async {
    final backup = await source();
    final dir = _folder(backup);
    check(_busy.add(dir.absolute.path), '本地备份正在使用中');
    VaultCipher? cipher;
    try {
      if (!create && !await dir.exists() && ifEmpty != null) return ifEmpty();
      await _safeDir(dir);
      final files = await dir
          .list(followLinks: false)
          .where(
            (e) =>
                e is File &&
                p.basename(e.path).startsWith(_prefix) &&
                validId.hasMatch(p.basename(e.path).substring(_prefix.length)),
          )
          .cast<File>()
          .toList();
      if (files.isEmpty && ifEmpty != null) return ifEmpty();
      try {
        cipher = await _historyCipher(dir, files);
      } on VaultFailure {
        rethrow;
      } catch (_) {
        throw VaultFailure(_missing);
      }
      final points = <_LocalPoint>[];
      for (final file in files) {
        try {
          final id = p.basename(file.path).substring(_prefix.length);
          check(await file.length() <= _limit + 40, _broken);
          final bytes = await vaultFrame(
            cipher.call,
            'local-history/1/$id',
            await file.readAsBytes(),
          );
          points.add(
            _LocalPoint(file, id, jsonDecode(utf8.decode(bytes)) as Json),
          );
        } catch (_) {
          // A damaged version must not strand older versions. Do not prune
          // any objects when a manifest could not be authenticated.
          if (create) throw VaultFailure(_broken);
        }
      }
      check(files.isEmpty || points.isNotEmpty, _broken);
      points.sort((a, b) => b.at.compareTo(a.at));
      return await action(backup, dir, cipher, points);
    } finally {
      cipher?.dispose();
      _busy.remove(dir.absolute.path);
    }
  }

  BookCache _cache(Directory dir, VaultCipher cipher) => BookCache(
    dir,
    (name, data, {seal = false}) =>
        vaultFrame(cipher.call, 'local-history/1/$name', data, seal: seal),
  );

  Future<List<LocalVersion>> list() => _use<List<LocalVersion>>(
    (_, _, _, points) async => points.map((e) => e.version).toList(),
    ifEmpty: () => [],
  );

  Future<LocalResult> capture(int keep) => _use((
    backup,
    dir,
    cipher,
    points,
  ) async {
    check(localVersionCounts.contains(keep), '保留数量无效');
    final snapshot = await backup.db.transaction(_snapshot);
    final local = await backup._files(snapshot);
    if (!_rows(
      snapshot,
      'books',
    ).any((b) => local.containsKey(b['file_path']))) {
      // Never evict the last good version just because the shelf was emptied.
      return (created: false, skipped: _rows(snapshot, 'books').length);
    }
    final catalog = await _Catalog.collect(snapshot, local);
    final before = backup._stamp(catalog.files);
    final cache = _cache(dir, cipher);
    final latest = points.firstOrNull;
    final stamps = <String, String>{}, reuse = <String, String>{};
    for (final e in catalog.files.entries) {
      final stamp =
          '${p.basename(e.value.path)}/${fileStamp(await e.value.stat())}';
      stamps[e.key] = stamp;
      if (latest != null && latest.data['sources'][e.key] == stamp) {
        reuse[e.key] = latest.catalog['hashes'][e.key] as String;
      }
    }
    await catalog.sealCatalog(reuse: reuse);
    await catalog.validate();
    final blobs = <String, Json>{};
    final staged = <String>[];
    try {
      for (final e in catalog.files.entries) {
        final hash = catalog.digest(e.key);
        if (blobs.containsKey(hash)) continue;
        final key = 'book/$hash';
        final size = await e.value.contentLength();
        for (final point in points) {
          final old = point.blobs[hash] as Json?;
          if (old == null) continue;
          final book = BookObject(key, size, old);
          final path = p.join(dir.path, 'send-${book.id}');
          if (await FileSystemEntity.type(path, followLinks: false) ==
                  FileSystemEntityType.file &&
              fileStamp(await File(path).stat()) == old['stamp']) {
            blobs[hash] = old;
            break;
          }
        }
        if (blobs.containsKey(hash)) continue;
        final entry = await cache.stage(key, size, e.value.openContent());
        final id = entry['id'] as String;
        staged.add(id);
        final stored = File(p.join(dir.path, 'send-$id'));
        check(await _hash(stored) == entry['sha256'], _broken);
        blobs[hash] = {
          ...entry,
          'size': size,
          'stamp': fileStamp(await stored.stat()),
        };
      }
      checkStable(backup._stamp(catalog.files) == before, _changed);
      final changed =
          latest == null ||
          staged.isNotEmpty ||
          hashOf(latest.catalog) != hashOf(catalog.data);
      if (changed) {
        final id = token();
        final data = <String, dynamic>{
          'at': clock().millisecondsSinceEpoch,
          'catalog': catalog.data,
          'blobs': blobs,
          'sources': stamps,
          'bytes': catalog.info.bytes,
        };
        final frame = 'local-history/1/$id';
        final plain = utf8.encode(jsonEncode(data));
        check(plain.length <= _limit, '本地备份目录过大');
        final temp = File(p.join(dir.path, 'tmp-$id'));
        try {
          await temp.writeAsBytes(
            await vaultFrame(cipher.call, frame, plain, seal: true),
            flush: true,
          );
          check(
            same(
              plain,
              await vaultFrame(cipher.call, frame, await temp.readAsBytes()),
            ),
            _broken,
          );
          final saved = await temp.rename(p.join(dir.path, '$_prefix$id'));
          staged.clear();
          points.insert(0, _LocalPoint(saved, id, data));
        } finally {
          if (await temp.exists()) await temp.delete();
        }
      }
      // Only collect unreferenced files after the replacement is durable.
      for (final point in points.skip(keep)) {
        await point.file.delete();
      }
      final live = {
        for (final point in points.take(keep))
          for (final b in point.blobs.values) b['id'] as String,
      };
      await for (final f in dir.list(followLinks: false)) {
        final name = p.basename(f.path);
        if (f is File &&
            name.startsWith('send-') &&
            validId.hasMatch(name.substring(5)) &&
            !live.contains(name.substring(5))) {
          await f.delete();
        }
      }
      return (created: changed, skipped: catalog.skipped);
    } finally {
      for (final id in staged) {
        await cache.discardUpload(id);
      }
    }
  }, create: true);

  Future<RestoreMode?> restore(
    String id,
    Future<RestoreMode?> Function(RestorePreview) choose,
  ) => _use((backup, dir, cipher, points) async {
    final point = points.where((e) => e.id == id).firstOrNull;
    check(point != null, '版本已过期，请刷新后重试');
    final cache = _cache(dir, cipher);
    return backup._scoped((work) async {
      final files = <String, File>{};
      final catalog = _Catalog(point!.catalog, files, point.catalog['skipped']);
      for (final entry in (point.catalog['hashes'] as Json).entries) {
        final name = entry.key, hash = entry.value as String;
        final info = point.blobs[hash] as Json;
        final book = BookObject('book/$hash', info['size'], info);
        final file = File(
          p.join(work.path, 'object-${token()}${p.extension(name)}'),
        );
        try {
          await file.storeContent(book.size, cache.stagedPlain(book));
          check(await _hash(file) == hash, _broken);
        } on FileSystemException {
          throw VaultFailure('无法还原备份文件，请检查剩余空间或尝试其他版本。');
        } catch (_) {
          throw VaultFailure(_broken);
        }
        files[name] = file;
      }
      await catalog.validate();
      return backup._import(catalog, choose);
    });
  });
}
