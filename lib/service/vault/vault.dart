import 'package:anx_reader/service/local_library/files.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:sodium/sodium.dart' show SodiumException;

import '../book_cover.dart';
import 'book_object.dart';
import 'diagnostics.dart';
import 'key.dart';
import 'library.dart';
import 'transport.dart';

part 'history.dart';

typedef Cipher = Future<List<int>> Function(
  bool,
  List<int>,
  Uint8List,
  Uint8List,
);
typedef Journal = Map<String, Json>;
typedef Tips = Map<String, List<Json>>;
typedef Result = ({
  String digest,
  int version,
  int conflicts,
  int missingCovers,
  int count,
  bool conditional,
});
String hashOf(Object? data) =>
    sha256.convert(utf8.encode(jsonEncode(data))).toString();

// Both cloud objects and offline backups use this authenticated envelope.
// Callers use distinct context names to prevent cross-format substitution.
Future<List<int>> vaultFrame(
  Cipher cipher,
  String name,
  List<int> data, {
  bool seal = false,
}) async {
  check(seal || data.length >= 40);
  final nonce = seal
      ? randomBytes(24)
      : Uint8List.fromList(data.sublist(0, 24));
  final output = await cipher(
    seal,
    seal ? data : data.sublist(24),
    nonce,
    utf8.encode('anx-vault/v1/$name'),
  );
  if (!seal) return output;
  return Uint8List(nonce.length + output.length)
    ..setAll(0, nonce)
    ..setAll(nonce.length, output);
}

class Vault {
  Vault(this.store, this.dir, this.cipher, {this.clock = DateTime.now});
  final DateTime Function() clock;
  final Store store;
  final Directory dir;
  final Cipher cipher;
  static const chunkSize = frameSize;
  late final _books = BookTransfer(store, dir, _crypt);
  static final _busy = <String>{};
  File _file(String name) => File('${dir.path}/$name');
  Future<List<int>> _crypt(
    String name,
    List<int> data, {
    bool seal = false,
  }) async {
    try {
      return await vaultFrame(cipher, name, data, seal: seal);
    } on VaultUnlockFailure catch (e) {
      if (name.startsWith('book/') || name.startsWith('block/')) {
        throw e.at('书籍文件', '请先同步书架，再重新下载这本书。');
      }
      rethrow;
    }
  }

  // Batch all small operations in one authenticated envelope. Never rely
  // on padding for resistance to key guessing. Book blocks stay streamable.
  static const _recordUnit = 4096;
  Future<List<int>> _pack(String name, Json data) {
    final payload = utf8.encode(jsonEncode(data));
    final length =
        ((payload.length + 4 + _recordUnit - 1) ~/ _recordUnit) * _recordUnit;
    check(length <= 32 * 1024 * 1024 - 40 || name == 'local', '目录超出样机容量');
    final framed = Uint8List(length);
    ByteData.sublistView(framed).setUint32(0, payload.length);
    framed.setAll(4, payload);
    framed.setAll(payload.length + 4, randomBytes(length - payload.length - 4));
    return _crypt(name, framed, seal: true);
  }

  Future<Json> _unpack(
    String name,
    List<int> data, {
    int branch = 0,
    bool verifiedHead = false,
  }) async {
    final (location, stage, hint) = switch (name) {
      'local' => (
        '本机同步记录',
        SyncStage.openJournal,
        '请保留本机数据，核对这台设备上次同步使用的书库主密码。',
      ),
      'head' => (
        '云端书库主目录',
        SyncStage.openHead,
        '请核对云端目录和原书库主密码。如果都正确，请在原设备检查书库。',
      ),
      _ => (
        '云端分支记录（第 $branch 份）',
        SyncStage.openBranch,
        verifiedHead
            ? '云端主目录已通过验证。请在原设备检查这份书库，保留云端文件。'
            : '请核对云端目录，在原设备检查书库并保留云端文件。',
      ),
    };
    SyncDiagnostics.record(stage);
    // Both generations pad the catalog to 4 KiB. Only the password format
    // adds a 20-byte header to the 24-byte nonce and 16-byte tag.
    final overhead = data.length % _recordUnit;
    final invalidLength =
        data.length < _recordUnit || (overhead != 40 && overhead != 60);
    final invalidHeader =
        overhead == 60 && !PasswordCipher.hasHeader(data, offset: 24);
    if (invalidLength || invalidHeader) {
      if (name != 'local') {
        final prefix = utf8
            .decode(data.take(128).toList(), allowMalformed: true)
            .trimLeft()
            .toLowerCase();
        if (prefix.startsWith('<!doctype html') || prefix.startsWith('<html')) {
          throw VaultRecordFailure('读取$location时收到了网页。请检查网盘地址、登录状态和代理设置。');
        }
      }
      if (!invalidLength) {
        throw VaultRecordFailure('$location的加密格式无法识别。请核对应用版本和文件完整性。');
      }
      throw VaultRecordFailure(
        name == 'local'
            ? '本机同步记录长度异常，文件可能不完整。请保留本机数据，检查磁盘状态。'
            : '$location长度异常，下载可能不完整。请重新同步并检查云端文件。',
      );
    }
    final Uint8List framed;
    try {
      framed = Uint8List.fromList(await _crypt(name, data));
    } on VaultUnlockFailure catch (e) {
      throw e.at(location, overhead == 40 ? '如果是旧版书库，请使用原先生成的完整密钥。' : hint);
    }
    final invalid = VaultRecordFailure('$location已通过解密验证，但记录格式异常。请检查应用版本。');
    if (framed.isEmpty || framed.length % _recordUnit != 0) throw invalid;
    final length = ByteData.sublistView(framed).getUint32(0);
    if (length > framed.length - 4 ||
        framed.length - 4 - length >= _recordUnit) {
      throw invalid;
    }
    try {
      final value = jsonDecode(
        utf8.decode(Uint8List.sublistView(framed, 4, 4 + length)),
      );
      if (value is! Json || value['version'] is! int) throw invalid;
      if (name == 'local') {
        if (value['pending'] is! Json ||
            value['tracked'] is! Json ||
            value['branches'] is! Json ||
            value['confirmed'] is! Json) {
          throw invalid;
        }
      } else if (value['version'] <= 0 || value['events'] is! List) {
        throw invalid;
      }
      return value;
    } on FormatException {
      throw invalid;
    }
  }

  Future<void> _atomic(String name, List<int> bytes) async {
    final tmp = _file('tmp-${token()}');
    await tmp.writeAsBytes(bytes, flush: true);
    await tmp.rename(_file(name).path);
  }

  Future<void> _save(Json state) async {
    await _atomic('state', await _pack('local', state));
  }

  Future<Json> _load() async {
    if (!await _file('state').exists()) {
      return {
        'device': token(),
        'seq': 0,
        'version': 0,
        'tracked': <String, dynamic>{},
        'pending': <String, dynamic>{},
        'confirmed': <String, dynamic>{},
        'branches': <String, dynamic>{},
      };
    }
    try {
      return await _unpack('local', await _file('state').readAsBytes());
    } on FileSystemException {
      throw VaultRecordFailure('无法读取本机同步记录，请检查文件权限和磁盘状态。');
    }
  }

  Future<void> _queue(
    Json state,
    Library library,
    Tips existing,
    Journal events,
    Map<String, String> removedTimes,
  ) async {
    final tracked = state['tracked'] as Json;
    final pending = state['pending'] as Json;
    final objects = <String, Json>{
      for (final e in [
        for (final id in state['recovered'] ?? const [])
          if (events.containsKey(id)) events[id]!,
        ...existing.values.expand((list) => list),
        ...pending.values,
      ])
        if (e['object'] != null) objectKey(e['key'], e['value']): e['object'],
    };
    for (final key in {...tracked.keys, ...library.keys}) {
      final row = library[key];
      // Missing cached artwork is repaired on pull. Only a removed book
      // can cause a cover tombstone.
      final cover = key.startsWith('cover/');
      if (cover &&
          row == null &&
          library.containsKey('book/${key.substring(6)}')) {
        continue;
      }
      final old = tracked[key] as Json?;
      final fingerprint = hashOf(row?.value);
      final matches = existing[key];
      // Convert legacy split objects only when the original is already local.
      // A new device must never fetch a book just for migration.
      final migrate =
          key.startsWith('book/') &&
          row?.file != null &&
          matches != null &&
          !_diverged(matches) &&
          matches.first['value'] != null &&
          !objects.containsKey(key);
      if (old?['hash'] == fingerprint && !migrate) continue;
      if (old == null &&
          matches != null &&
          matches.every((e) => hashOf(e['value']) == fingerprint)) {
        tracked[key] = {
          'hash': fingerprint,
          'ids': [for (final e in matches) e['id']],
        };
        if (!migrate) continue;
      }
      final id = token();
      Json? object;
      if (row != null && (key.startsWith('book/') || cover)) {
        final content = objectKey(key, row.value);
        object = objects[content];
        if (object == null) {
          check(row.file != null, '云端原书引用缺失，已停止同步');
          object = await _books.stage(
            content,
            row.value['size'],
            row.file!.openContent(),
          );
        }
      }
      final parent = tracked[key] as Json?;
      final event = <String, dynamic>{
        'device': state['device'],
        'seq': ++state['seq'],
        'id': id,
        'key': key,
        'parents': parent == null
            ? <String>[]
            : parent['ids'] ?? [parent['id']],
        'value': row?.value,
        if (row == null &&
            removedTimes.containsKey(key) &&
            removedTimes[key] == parent?['hash'])
          'timeRemoval': parent!['hash'],
        if (object != null) 'object': object,
      };
      pending[id] = event;
      tracked[key] = {'hash': fingerprint, 'id': id};
    }
    if (pending.isNotEmpty) await _save(state);
  }

  Stream<List<int>> _legacy(Json event, {bool local = false}) async* {
    final names = event['chunks'] as List;
    for (var i = 0; i < names.length; i++) {
      final name = names[i] as String;
      check(validId.hasMatch(name));
      final data = local
          ? await _file(name).readAsBytes()
          : (await store.get(name))?.bytes;
      check(data != null, '缺少旧版密文块');
      final plain = await _crypt('block/${event['id']}/$i/$name', data!);
      check(plain.isNotEmpty && plain.length <= chunkSize);
      yield plain;
    }
  }

  // Immutable event IDs may only be repeated with identical content.
  void _merge(Journal all, Json event) {
    final id = event['id'] as String;
    check(
      validId.hasMatch(id) &&
          validId.hasMatch(event['device']) &&
          event['seq'] is int &&
          event['seq'] > 0 &&
          {
            'book',
            'cover',
            'note',
            'progress',
            'report',
            'evidence',
          }.contains((event['key'] as String).split('/').first),
    );
    check(
      !all.containsKey(id) || hashOf(all[id]!) == hashOf(event),
      '同一事件的内容不同',
    );
    all[id] = event;
  }

  Tips _validate(Journal events) {
    final seqs = <String>{};
    final children = <String, int>{};
    final ordered = <String, Set<int>>{};
    for (final e in events.values) {
      if (e['key'].startsWith('cover/')) {
        check(RegExp(r'^cover/[0-9a-f]{64}$').hasMatch(e['key']));
        if (e['value'] != null) {
          check(coverFormats.contains(e['value']['format']), '封面格式无效');
          BookObject.fromEvent(e);
        }
      } else if (e['key'].startsWith('book/') && e['value'] != null) {
        if (e['object'] != null) {
          BookObject.fromEvent(e);
        } else {
          final names = e['chunks'] as List;
          check(
            RegExp(r'^book/[0-9a-f]{64}$').hasMatch(e['key']) &&
                names.isNotEmpty &&
                names.every((n) => validId.hasMatch(n)),
          );
        }
      }
      check(seqs.add('${e['device']}:${e['seq']}'), '设备序号冲突');
      (ordered[e['device']] ??= <int>{}).add(e['seq']);
      for (final id in e['parents'] as List) {
        final parent = events[id];
        check(
          parent != null &&
              parent['key'] == e['key'] &&
              (parent['device'] != e['device'] || parent['seq'] < e['seq']),
          '缺少父修订',
        );
        children[id] = (children[id] ?? 0) + 1;
      }
    }
    for (final numbers in ordered.values) {
      check(numbers.every((n) => n <= numbers.length), '操作序号不连续');
    }
    // Edits may descend from a revision downloaded from another device.
    final tips = <String, List<Json>>{};
    final leaves = <Json>[];
    for (final event in events.values.where(
      (e) => !children.containsKey(e['id']),
    )) {
      (tips[event['key']] ??= []).add(event);
      leaves.add(event);
    }
    var visited = 0;
    while (leaves.isNotEmpty) {
      final event = leaves.removeLast();
      visited++;
      for (final id in event['parents'] as List) {
        final remaining = children[id]! - 1;
        children[id] = remaining;
        if (remaining == 0) leaves.add(events[id]!);
      }
    }
    check(visited == events.length, '修订记录出现循环');
    return tips;
  }

  bool _diverged(List<Json> tips) {
    if (tips.length == 1) return false;
    final first = hashOf(tips.first['value']);
    return tips.skip(1).any((e) => hashOf(e['value']) != first);
  }

  // A single unavailable or corrupt cover must not prevent the rest of
  // the shelf from opening. A failed image never advances its local revision.
  Future<File?> _fetchCover(Json event) async {
    try {
      return await _books.download(BookObject.fromEvent(event));
    } on StorageAuthorizationFailure {
      rethrow;
    } catch (e) {
      if (e is VaultFailure ||
          e is IOException ||
          e is TimeoutException ||
          e is SodiumException) {
        return null;
      }
      rethrow;
    }
  }

  Future<(int, int)> _apply(
    LibrarySnapshot snapshot,
    Tips tips,
    Json state,
  ) async {
    final covers = <String, File>{};
    var missing = 0, skipped = 0;
    final tracked = Json.from(state['tracked']);
    final changes = <String, Json>{};
    final available = <String>{
      ...snapshot.library.keys.where((k) => k.startsWith('book/')),
    };
    for (final entry in tips.entries) {
      if (entry.key.startsWith('book/') &&
          !_diverged(entry.value) &&
          entry.value.first['value'] != null) {
        available.add(entry.key);
      }
    }
    for (final entry in tips.entries) {
      final key = entry.key, heads = entry.value;
      final event = heads.first;
      if (_diverged(heads)) continue;
      if (event['value'] == null) {
        if (!key.startsWith('report/')) continue;
        final local = snapshot.library[key];
        if (local != null) {
          final known = tracked[key] as Json?;
          final expected = hashOf(local.value);
          final ids = known?['ids'] ?? [known?['id']];
          if (known?['hash'] != expected ||
              !heads.every(
                (e) =>
                    e['timeRemoval'] == expected &&
                    (ids as List).isNotEmpty &&
                    ids.every((id) => (e['parents'] as List).contains(id)),
              )) {
            skipped++;
            continue;
          }
          changes[key] = event;
        }
        tracked[key] = {
          'hash': hashOf(null),
          'ids': [for (final e in heads) e['id']],
        };
        continue;
      }
      if (!available.contains('book/${key.split('/')[1]}')) continue;
      final fingerprint = hashOf(event['value']);
      if (hashOf(snapshot.library[key]?.value) != fingerprint) {
        if (key.startsWith('cover/')) {
          final file = await _fetchCover(event);
          if (file == null) {
            missing++;
            continue;
          }
          covers[key] = file;
        }
        changes[key] = event;
      }
      tracked[key] = {
        'hash': fingerprint,
        'ids': [for (final head in heads) head['id']],
      };
    }
    state['paths'] = snapshot.paths;
    await snapshot.apply(changes, covers, () => _save(state));
    state['tracked'] = tracked;
    return (missing, skipped);
  }

  // Only publish newly created bodies. A title or author edit references the
  // existing immutable object. A CAS retry need not resend verified content.
  Future<void> _publish(Json state, Set<String> published) async {
    final pending = state['pending'] as Json;
    for (final e in pending.values) {
      if (e['object'] == null) continue;
      final book = BookObject.fromEvent(e);
      if (published.contains(book.name)) continue;
      try {
        await _books.publish(book);
      } on VaultFailure {
        // A server can leave a partial PUT behind. Never replace that path.
        // Keep the same staged bytes and authenticated frame identity.
        final next = token();
        for (final other in pending.values) {
          if (other['object']?['id'] == book.id) other['object']['name'] = next;
        }
        await _save(state);
        rethrow;
      }
      published.add(book.name);
    }
  }

  // Pending work can outlive both a password change and the transition
  // from individual block files. Never mutate already committed events.
  Future<void> _preparePending(
    Json state,
    Vault? previous,
    Journal remote,
  ) async {
    final pending = state['pending'] as Json;
    final migrated = <String, Json>{};
    final known = {
      for (final e in remote.values)
        if (e['object'] != null) e['object']['id'],
    };
    for (final id in pending.keys.toList()) {
      final event = pending[id] as Json;
      if (remote.containsKey(id)) {
        check(hashOf(remote[id]) == hashOf(event), '待上传记录与远端不一致');
        continue;
      }
      if (event['value'] == null ||
          !(event['key'].startsWith('book/') ||
              event['key'].startsWith('cover/'))) {
        continue;
      }
      final object = event['object'] as Json?;
      if (object != null &&
          (previous == null || known.contains(object['id']))) {
        continue;
      }
      final key = objectKey(event['key'], event['value']);
      event['object'] = migrated[key] ??= await _books.stage(
        key,
        event['value']['size'],
        object == null
            ? (previous ?? this)._legacy(event, local: true)
            : previous!._books.stagedPlain(BookObject.fromEvent(event)),
      );
      event.remove('chunks');
    }
  }

  Future<(Blob?, Journal, Map<String, String>, int)> _remote(
    Json state,
    bool requireExisting, {
    _HistoryIndex? history,
  }) async {
    final head = await store.get('head');
    final branches = await store.branches();
    final events = <String, Json>{};
    final summaries = <String, String>{};
    int version = 0;
    var branch = 0;
    for (final name in [if (head != null) 'head', ...branches]) {
      if (name != 'head') {
        branch++;
        if (!name.startsWith('branch-') ||
            !validId.hasMatch(name.substring(7))) {
          throw VaultRecordFailure('云端分支文件名格式异常。请检查同步目录中是否有重命名的文件。');
        }
      }
      final blob = name == 'head' ? head : await store.get(name);
      if (blob == null) {
        throw VaultRecordFailure('未找到云端分支记录（第 $branch 份）。请稍后重新同步。');
      }
      final data = await _unpack(
        name,
        blob.bytes,
        branch: branch,
        verifiedHead: summaries.containsKey('head'),
      );
      history?.add(data['history'] as Json?);
      final v = data['version'] as int;
      if (v > version) version = v;
      summaries[name] = hashOf(data);
      for (final event in data['events'] as List) {
        _merge(events, event);
      }
    }
    if (requireExisting && version == 0) {
      throw VaultHistoryFailure('没有找到已连接的书库，已停止同步，请核对目录');
    }
    final confirmed = state['confirmed'] as Json;
    if (!(version >= state['version'] &&
        confirmed.entries.every(
          (e) => events.containsKey(e.key) && hashOf(events[e.key]!) == e.value,
        ) &&
        (state['branches'] as Json).entries.every(
          (e) => summaries[e.key] == e.value,
        ))) {
      throw VaultHistoryFailure('检测到历史回退或分支缺失，停止同步');
    }
    return (head, events, summaries, version);
  }

  Json _bookEvent(Json state, String path, {Journal? remote}) {
    final row = state['paths']?[path];
    check(row != null, '这本书没有已同步的云端副本，请先同步书架');
    final key = 'book/${row['hash']}';
    final events = remote ?? Journal.from(state['events']);
    final heads = _validate(events)[key];
    check(
      heads != null && !_diverged(heads) && heads.first['value'] != null,
      '找不到唯一的云端版本，请先同步或处理书籍冲突',
    );
    final event = heads!.first;
    check(event['value']['size'] == row['size']);
    return event;
  }

  Future<void> downloadBook(
    Directory books,
    String path, {
    BookProgress? progress,
    Future<void> Function()? checkCurrent,
  }) async {
    check(_busy.add(dir.absolute.path), '保险库正在同步');
    try {
      final target = bookFile(books, path);
      final event = _bookEvent(await _load(), path);
      await books.create(recursive: true);
      File temp;
      if (event['object'] != null) {
        temp = await _books.download(
          BookObject.fromEvent(event),
          progress: progress,
        );
      } else {
        // Existing v1 libraries can be opened on demand without bulk migration.
        temp = _file('old-${token()}.anx-part');
        try {
          await temp.storeContent(event['value']['size'], _legacy(event));
          check(
            await temp.contentLength() == event['value']['size'] &&
                event['key'] ==
                    'book/${await sha256.bind(temp.openContent()).first}',
          );
        } catch (_) {
          if (await temp.exists()) await temp.delete();
          rethrow;
        }
      }
      await checkCurrent?.call();
      check(
        await FileSystemEntity.type(target.path, followLinks: false) ==
            FileSystemEntityType.notFound,
        '本地原书已经存在，未覆盖',
      );
      await temp.moveContent(target);
    } finally {
      _busy.remove(dir.absolute.path);
    }
  }

  Future<void> removeLocalBook(
    Directory books,
    String path, {
    required bool verifyRemote,
    Future<void> Function()? checkCurrent,
  }) async {
    check(_busy.add(dir.absolute.path), '保险库正在同步');
    try {
      final state = await _load();
      final event = _bookEvent(state, path);
      final file = bookFile(books, path);
      check(
        await FileSystemEntity.type(file.path, followLinks: false) ==
            FileSystemEntityType.file,
        '本地原书不存在',
      );
      final stamp = fileStamp(await file.stat());
      if (verifyRemote) {
        final (_, events, _, _) = await _remote(state, true);
        final current = _bookEvent(state, path, remote: events);
        if (current['object'] != null) {
          await _books.verify(BookObject.fromEvent(current));
        } else {
          check(
            'book/${await sha256.bind(_legacy(current)).first}' == event['key'],
            '云端原书校验失败，已保留本地文件',
          );
        }
      }
      // Skipping the network check never authorizes deleting an unsynced file.
      check(
        'book/${await sha256.bind(file.openContent()).first}' == event['key'],
        '本地原书有未同步的变更，已保留文件',
      );
      await checkCurrent?.call();
      check(stamp == fileStamp(await file.stat()), '原书正在修改，请稍后再试');
      await file.delete();
    } finally {
      _busy.remove(dir.absolute.path);
    }
  }

  Future<Result> run({
    Library? upload,
    LibrarySnapshot? snapshot,
    Cipher? previousLocal,
    bool requireExisting = false,
    BackupRetention? retention,
    Duration readingInterval = const Duration(hours: 1),
  }) async {
    check(retention == null || (upload == null && snapshot == null));
    check(_busy.add(dir.absolute.path), '保险库正在同步');
    try {
      await dir.create(recursive: true);
      Json state;
      Vault? previous;
      try {
        state = await _load();
      } on VaultUnlockFailure {
        if (previousLocal == null) rethrow;
        // Old keys are allowed only for our own journal, never remote data.
        previous = Vault(store, dir, previousLocal);
        state = await previous._load();
      }
      final staged = <String>{
        if (upload != null || snapshot != null)
          for (final e in (state['pending'] as Json).values)
            if (e['object'] != null) e['object']['id'] as String,
      };
      final known = state['version'] > 0;
      final published = <String>{};
      // No probe writes on read-only sync. Verify the storage protocol on
      // first use and recheck before replacing a shared pointer.
      bool? cas = known ? null : await store.probe();
      for (var attempt = 0; attempt < 5; attempt++) {
        SyncDiagnostics.record(SyncStage.directory);
        final history = _HistoryIndex();
        final (head, events, summaries, current) = await _remote(
          state,
          requireExisting || known || retention != null,
          history: history,
        );
        var version = current;
        final existing = _validate(events);
        for (final e in events.values) {
          if (e['object'] != null) published.add(BookObject.fromEvent(e).name);
        }
        if (snapshot != null && attempt == 0) {
          SyncDiagnostics.record(SyncStage.catalog);
          final links = state['paths'] ??= <String, dynamic>{};
          await snapshot.project(links);
          snapshot = await snapshot.separateEditions(links, () => _save(state));
          upload = snapshot.library;
          if (snapshot.localRestore != null &&
              state['restore'] != snapshot.localRestore) {
            // Absence after a local replacement is not a deletion request.
            // Keep authenticated ancestry and rollback protection intact.
            final present = snapshot.library;
            (state['tracked'] as Json).removeWhere(
              (key, _) => !present.containsKey(key),
            );
            state['restore'] = snapshot.localRestore;
          }
        }
        // Only the authenticated directory is needed to merge metadata.
        if (upload != null && attempt == 0) {
          await snapshot?.ensureCurrent();
          try {
            await _preparePending(state, previous, events);
          } on VaultUnlockFailure catch (e) {
            throw e.at('本机待上传的文件', '请保留本机原书和同步记录，核对上次同步使用的书库主密码。');
          }
          await _queue(
            state,
            upload,
            existing,
            events,
            snapshot?.removedTimes ?? const {},
          );
        }
        final pending = state['pending'] as Json;
        // An authenticated empty manifest lets even an empty library establish
        // a password. A bare 404 must never suffice to remember credentials.
        final initialize = version == 0 && snapshot != null && !known;
        final changed =
            upload != null &&
            (initialize || pending.keys.any((id) => !events.containsKey(id)));
        final commit =
            changed || (retention != null && retention != history.policy);
        final now = clock().toUtc();
        if (changed) {
          history.beforeChange(
            events,
            existing,
            pending.values,
            now,
            readingInterval,
          );
        }
        if (commit && cas == null) {
          final target = store;
          if (state['conditional'] == false && target is ImmutableWrites) {
            target.useImmutableWrites();
            cas = false;
          } else {
            cas = await store.probe();
          }
        }
        final conditional =
            (cas ?? state['conditional'] == true) &&
            (head == null || strong(head.tag));
        if (upload != null) {
          for (final e in pending.values) {
            _merge(events, e);
          }
        }
        if (events.isEmpty && version == 0 && !initialize) {
          return (
            digest: hashOf([]),
            version: 0,
            count: 0,
            conflicts: 0,
            missingCovers: 0,
            conditional: conditional,
          );
        }
        final tips = _validate(events);
        final conflicts = tips.values.where(_diverged).length;
        final sorted = events.keys.toList()..sort();
        if (commit) {
          SyncDiagnostics.record(SyncStage.upload);
          await snapshot?.ensureCurrent();
          if (upload != null) await _publish(state, published);
          final name = conditional ? 'head' : 'branch-${token()}';
          final data = {
            'version': ++version,
            'history': history.write(now, retention),
            'events': [for (final id in sorted) events[id]],
          };
          final bytes = await _pack(name, data);
          check(bytes.length <= 32 * 1024 * 1024, '目录超出样机容量');
          if (!await store.put(
            name,
            bytes,
            match: conditional ? head?.tag : null,
          )) {
            continue;
          }
          final actual = await store.get(name);
          SyncDiagnostics.record(SyncStage.verify);
          if (actual == null || !same(actual.bytes, bytes)) continue;
          summaries[name] = hashOf(data);
        }
        final hashes = {for (final id in sorted) id: hashOf(events[id]!)};
        final digest = hashOf([version, hashes]);
        SyncDiagnostics.record(SyncStage.merge);
        final (missingCovers, skipped) = snapshot == null
            ? (0, 0)
            : await _apply(snapshot, tips, state);
        state['confirmed'] = hashes;
        state['events'] = events;
        state['version'] = version;
        state['conditional'] = conditional;
        state['branches'] = summaries..remove('head');
        state['digest'] = digest;
        if (upload != null) {
          for (final e in pending.values) {
            if (e['object'] != null) staged.add(e['object']['id']);
          }
          pending.clear();
          state.remove('recovered');
        }
        await _save(state);
        for (final id in staged) {
          await _books.discardUpload(id);
        }
        return (
          digest: digest,
          version: version,
          conflicts: conflicts + skipped,
          missingCovers: missingCovers,
          count: events.length,
          conditional: conditional,
        );
      }
      throw VaultRetry('目录持续变化，队列已保留，请稍后重试');
    } finally {
      _busy.remove(dir.absolute.path);
    }
  }
}
