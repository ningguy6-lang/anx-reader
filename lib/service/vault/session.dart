import 'package:anx_reader/service/library_files.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../config/shared_preference_provider.dart';
import '../../dao/database.dart';
import '../../models/book.dart';
import '../../utils/get_path/get_base_path.dart';
import '../backup/legacy_webdav.dart';
import '../backup/local_backup.dart';
import '../backup/schedule.dart';
import '../local_library/protection.dart';
import '../sync/webdav_connection.dart' show ConfirmWebDavHttp;
import 'account.dart';
import 'book_object.dart';
import 'cloud_store.dart';
import 'device_store.dart';
import 'diagnostics.dart';
import 'key.dart';
import 'library.dart';
import 'transport.dart';
import 'vault.dart';
import 'vault_cipher.dart';

export 'account.dart';
export '../backup/schedule.dart';

typedef SyncRunner = Future<Result> Function(
  VaultAccount account,
  String appToken,
  PasswordCipher cipher,
  PasswordCipher? previous,
  bool requireExisting,
);

enum BookAction { download, removeVerified, removeOffline }

Directory _journal(Directory root, VaultAccount account) {
  final id = hashOf(account.journalKey);
  return Directory('${root.path}/vault-v1/$id');
}

Future<Result> _sync(
  VaultAccount account,
  String token,
  PasswordCipher cipher,
  PasswordCipher? previous,
  bool requireExisting,
  Duration readingInterval,
) async {
  final store = openVaultStore(account, token);
  try {
    final root = await getAnxDocumentDir();
    SyncDiagnostics.record(SyncStage.snapshot);
    final snapshot = await captureLibrary(
      await DBHelper().database,
      getFileDir(path: root.path),
      covers: getCoverDir(path: root.path),
    );
    return await Vault(store, _journal(root, account), cipher.call).run(
      snapshot: snapshot,
      previousLocal: previous?.call,
      requireExisting: requireExisting,
      readingInterval: readingInterval,
    );
  } finally {
    store.close();
  }
}

// Bind revocable storage credentials to the exact destination.
// Never recover the user's vault password.
class _Access {
  final VaultAccount account;
  final PasswordCipher cipher;
  final String sealed;
  _Access(this.account, this.cipher, this.sealed);

  static Uint8List _aad(VaultAccount account) =>
      utf8.encode(jsonEncode(account.binding));

  static Future<_Access> create(
    VaultAccount account,
    PasswordCipher cipher,
    String token,
  ) async {
    final nonce = randomBytes(24);
    final plain = utf8.encode(token);
    try {
      final bytes = await cipher.call(true, plain, nonce, _aad(account));
      return _Access(account, cipher, base64.encode([...nonce, ...bytes]));
    } finally {
      plain.fillRange(0, plain.length, 0);
    }
  }

  Future<String> token() async {
    SyncDiagnostics.record(SyncStage.openCredential);
    const invalid = '本机保存的网盘登录凭据未通过验证。请重新填写网盘凭据。';
    List<int>? plain;
    try {
      final bytes = base64.decode(sealed);
      check(bytes.length >= 40);
      plain = await cipher.call(
        false,
        bytes.sublist(24),
        Uint8List.sublistView(bytes, 0, 24),
        _aad(account),
      );
      return utf8.decode(plain);
    } on VaultFailure {
      throw StorageAuthorizationFailure(invalid);
    } on FormatException {
      throw StorageAuthorizationFailure(invalid);
    } finally {
      if (plain != null) plain.fillRange(0, plain.length, 0);
    }
  }

  String encode(
    bool paused,
    bool auto,
    String reason, {
    required bool needsPassword,
  }) => jsonEncode({
    'version': 1,
    ...account.toJson(),
    'access': sealed,
    'derived': cipher.deviceKeys(),
    'paused': paused,
    if (paused) 'pauseReason': reason,
    if (paused) 'needsPassword': needsPassword,
    'auto': auto,
  });

  static Future<_Access> decode(String record) async {
    final data = jsonDecode(record) as Json;
    check(data['version'] == 1);
    final cipher = await PasswordCipher.restore(data['derived'] as Json);
    try {
      final value = _Access(
        VaultAccount.restore(data),
        cipher,
        data['access'] as String,
      );
      await value.token(); // authenticate the endpoint before using it
      return value;
    } catch (_) {
      cipher.dispose();
      rethrow;
    }
  }
}

/// Single owner of the device's active vault. All network and storage
/// operations are serialized. Only transient failures schedule bounded retries.
class VaultSession extends ChangeNotifier {
  VaultSession(
    this._store, {
    SyncRunner? runner,
    this.preferences,
    LocalHistory? history,
    this.library,
    this.clock = DateTime.now,
  }) {
    localHistory =
        history ??
        LocalHistory(
          () async =>
              LocalBackup(await DBHelper().database, await getAnxDocumentDir()),
          const SystemDeviceStore.localHistory(),
          master: () => master.forLibrary(LibraryPurpose.history),
        );
    this.runner =
        runner ??
        (account, credential, cipher, previous, existing) => _sync(
          account,
          credential,
          cipher,
          previous,
          existing,
          Duration(minutes: cloudSchedule.timing.readingMinutes),
        );
  }
  static final device = VaultSession(
    const SystemDeviceStore(),
    preferences: () => Prefs().prefs,
  );
  final DeviceStore _store;
  late final SyncRunner runner;
  final TimingPreferences? preferences;
  final DateTime Function() clock;
  late final LocalHistory localHistory;
  LibraryProtection? library;
  PasswordCipher? _master;
  bool get hasMaster => _master != null;
  bool get configured => hasMaster || (library?.configured ?? false);
  PasswordCipher get master => _master ?? (throw VaultFailure('请先解锁书库主密码。'));
  bool needsPassword = false;
  late final localSchedule = BackupSchedule(
    'backup.local.v1',
    BackupTiming.local,
    _pump,
    preferences: preferences,
    clock: clock,
  );
  late final cloudSchedule = BackupSchedule(
    'backup.cloud.v1',
    BackupTiming.cloud,
    _pump,
    preferences: preferences,
    clock: clock,
  );
  bool _started = false;
  String? _lastCloudDigest;
  String backupMessage = '';
  _Access? _access;
  Timer? _timer;
  int _retries = 0;
  Completer<void>? _syncDone;
  HttpStore? _transfer;
  bool _cancelled = false;
  bool _deferredSync = false;
  bool managingBackup = false;
  Future<void>? _loading;
  bool _closed = false;
  bool busy = false, remember = false, paused = false;
  bool get auto => cloudSchedule.timing.enabled;
  bool _stored = false;
  String message = '';
  static const reenter = '自动同步已暂停。请在同步设置中重新输入书库主密码，验证云端书库。';
  VaultAccount? get account => _access?.account;
  bool get unlocked => _access != null && !paused;
  // A saved app password can only be used for its authenticated endpoint.
  // The original library reader has no upload or account configuration API.
  Future<LegacyWebDav?> openOriginalSource({
    ConfirmWebDavHttp? confirmHttp,
  }) async {
    await initialize();
    final access = _access;
    check(
      unlocked && access?.account.backend == VaultBackend.webdav,
      '请先解锁当前 WebDAV 连接，或临时填写原版地址',
    );
    final endpoint = access!.account;
    final credential = await access.token();
    check(unlocked && _access == access, '连接已更改，请重新读取');
    return LegacyWebDav.openTemporary(
      endpoint.address,
      endpoint.user,
      credential,
      confirmHttp: confirmHttp,
      authorized: () => !_closed && unlocked && _access == access,
    );
  }

  bool get canClear =>
      _access != null ||
      _stored ||
      (hasMaster && library?.requiresUnlock != true);
  bool get canRemember =>
      _store is! SystemDeviceStore || !SystemDeviceStore.locked;
  VoidCallback? onSynced;
  ValueChanged<String>? onPaused;

  Future<void> initialize() => _loading ??= _restore();
  Future<void> _restore() async {
    busy = true;
    localSchedule.restore();
    cloudSchedule.restore();
    try {
      final record = await _store.read();
      if (record == null) return;
      final data = jsonDecode(record) as Json;
      if (data['remember'] == false) {
        remember = false;
        cloudSchedule.timing = cloudSchedule.timing.copyWith(
          enabled: data['auto'] == true,
        );
        return;
      }
      final localOnly = data['version'] == 2 && data['kind'] == 'library';
      final access = localOnly ? null : await _Access.decode(record);
      final cipher =
          access?.cipher ??
          await PasswordCipher.restore(data['derived'] as Json);
      try {
        if (localOnly) {
          check(library?.configured == true);
          await library!.verify(cipher);
        } else {
          // Existing authenticated cloud records use the same Argon2 profile.
          await library?.bind(cipher);
        }
        if (_closed) return;
        _master = cipher;
        _access = access;
      } finally {
        if (!identical(cipher, _master)) cipher.dispose();
      }
      _stored = true;
      // Older authenticated records predate an explicit opt-in flag.
      remember = true;
      paused = data['paused'] == true;
      cloudSchedule.timing = cloudSchedule.timing.copyWith(
        enabled: data['auto'] == true,
      );
      if (paused) {
        message = data['pauseReason'] as String? ?? reenter;
        // Older device records stored only the original fixed message.
        needsPassword = data['needsPassword'] as bool? ?? message == reenter;
        onPaused?.call(message);
      }
    } catch (e) {
      _stored = true;
      paused = true;
      message = switch (e) {
        StorageAuthorizationFailure() => e.reason,
        VaultUnlockFailure() => e.reason,
        VaultFailure() ||
        FormatException() ||
        TypeError() => '本机保存的解锁记录格式异常。请手动解锁书库并重新连接网盘。',
        _ => '无法读取本机安全存储。本次可手动输入书库主密码，重新连接网盘。',
      };
    } finally {
      _finish();
    }
  }

  void _finish() {
    busy = false;
    if (_closed) return;
    _activate();
    notifyListeners();
    if (_deferredSync || localSchedule.ready || cloudSchedule.ready) {
      scheduleMicrotask(_pump);
    }
  }

  void _activate() {
    localSchedule.activate(
      _started && !_closed && (library == null || hasMaster),
    );
    cloudSchedule.activate(_started && !_closed && unlocked);
  }

  Future<void> startAutomation() async {
    await initialize();
    if (_started || _closed) return;
    _started = true;
    _activate();
    event(BackupTrigger.startup);
  }

  /// A password is kept only long enough to authenticate the marker. A
  /// remembered account must prove it belongs to this same library too.
  Future<void> unlockMaster(
    String password, {
    bool? save,
    bool? protect,
  }) async {
    await initialize();
    check(!busy && !_closed, '请等待当前任务完成。');
    final local = library;
    check(local != null, '书库尚未就绪，请稍后重试。');
    final candidate = PasswordCipher(password);
    busy = true;
    notifyListeners();
    try {
      await local!.bind(candidate);
      candidate.forgetPassword();
      if (protect != null) await local.request(candidate, protect);
      if (_closed) return;
      final wasLocked = !hasMaster;
      _master ??= candidate;
      if (!paused || _access == null) message = '';
      if (save != null && save != remember) {
        await _changeRemember(save);
      } else if (wasLocked && remember) {
        await _persist();
      }
      if (wasLocked && _started) {
        _activate();
        localSchedule.trigger(BackupTrigger.startup);
      }
    } finally {
      if (!identical(candidate, _master)) candidate.dispose();
      _finish();
    }
  }

  Future<void> cancelLibraryChange() async {
    final local = library;
    check(local != null && local.mode.pending && !local.mode.committing);
    await withBackup(() => local!.request(master, !local.mode.target));
  }

  void event(BackupTrigger trigger) {
    if (!_started || _closed) return;
    if (trigger == BackupTrigger.foreground && managingBackup) return;
    localSchedule.trigger(trigger);
    cloudSchedule.trigger(trigger);
  }

  void _pump() {
    if (_closed || busy) return;
    if (localSchedule.ready) {
      unawaited(backupNow());
    } else if (_deferredSync ||
        (cloudSchedule.ready && _timer?.isActive != true)) {
      if (!_deferredSync) _retries = 0;
      _deferredSync = false;
      unawaited(synchronize(automatic: true));
    }
  }

  Future<void> backupNow() async {
    await initialize();
    if (busy || _closed) return;
    localSchedule.begin();
    busy = managingBackup = true;
    _syncDone = Completer<void>();
    backupMessage = '正在备份到本机…';
    notifyListeners();
    var success = false;
    try {
      final result = await localHistory.capture(localSchedule.timing.keep);
      success = true;
      backupMessage = result.created ? '已保存新的本地版本' : '没有需要备份的新内容';
      if (result.skipped > 0) backupMessage += '。跳过 ${result.skipped} 本未下载的书';
    } on VaultFailure catch (e) {
      backupMessage = e.reason;
    } catch (_) {
      backupMessage = '本地备份失败，请检查可用空间和设备安全存储。';
    } finally {
      localSchedule.finish(success);
      _syncDone?.complete();
      _syncDone = null;
      managingBackup = false;
      _finish();
    }
  }

  Future<void> _persist() async {
    final access = _access;
    if (!remember || !hasMaster) return;
    try {
      await _store.write(
        access?.encode(paused, auto, message, needsPassword: needsPassword) ??
            jsonEncode({
              'version': 2,
              'kind': 'library',
              'derived': master.deviceKeys(),
              'auto': auto,
            }),
      );
      _stored = true;
    } catch (_) {
      // A previous record must not be reactivated after a failed replacement.
      try {
        await _store.delete();
        _stored = false;
        remember = false;
        message += ' 安全存储不可用，仅本次运行有效。';
      } catch (_) {
        _stored = true;
        paused = true;
        message = '无法更新或清除系统凭据，已暂停同步，请解锁系统安全存储并重试。';
      }
    }
  }

  // Opt-out must survive relaunch without retaining any account or key data.
  Future<void> _saveOptOut() async {
    if (_stored) return; // Do not replace an unreadable record.
    try {
      await _store.write(
        jsonEncode({'version': 1, 'remember': false, 'auto': auto}),
      );
    } catch (_) {
      message += ' 无法保存开关状态，下次启动请再次确认。';
    }
  }

  Future<void> setRemember(bool value) async {
    await initialize();
    if (busy || _closed || value == remember) return;
    busy = true;
    notifyListeners();
    try {
      await _changeRemember(value);
    } catch (_) {
      message = '无法清除系统保存的凭据，请解锁系统安全存储后重试。';
    } finally {
      _finish();
    }
  }

  Future<void> _changeRemember(bool value) async {
    if (!value && _stored) {
      await _store.delete();
      _stored = false;
    }
    remember = value;
    if (!paused || _access == null) message = '';
    if (value) {
      await _persist();
    } else {
      await _saveOptOut();
    }
  }

  Future<void> setAuto(bool value) => configureTiming(
    local: false,
    timing: cloudSchedule.timing.copyWith(enabled: value),
  );

  Future<void> configureTiming({
    required bool local,
    required BackupTiming timing,
  }) async {
    await initialize();
    if (busy || _closed) return;
    final task = local ? localSchedule : cloudSchedule;
    final previous = task.timing;
    busy = true;
    try {
      await task.configure(timing);
      if (!local && previous.enabled != timing.enabled) {
        _timer?.cancel();
        _deferredSync = false;
        if (remember) {
          await _persist();
        } else {
          await _saveOptOut();
        }
      }
      _activate();
      if (local && !previous.enabled && timing.enabled) task.request();
    } catch (_) {
      if (local) {
        backupMessage = '无法保存本机备份设置，请重试。';
      } else {
        message = '无法保存自动同步设置，请重试。';
      }
    } finally {
      _finish();
    }
  }

  Future<void> lock() async {
    await initialize();
    if (busy || _closed) return;
    busy = true;
    _timer?.cancel();
    // Local readers own their keys until the application exits.
    if (library?.requiresUnlock != true) {
      _master?.dispose();
      _master = null;
    }
    _access = null;
    needsPassword = false;
    paused = true;
    notifyListeners();
    try {
      if (_stored) await _store.delete();
      _stored = false;
      remember = false;
      message = hasMaster ? '已断开云端连接。本地书库会在退出后锁定。' : '已锁定并清除本机密钥。书库和云端数据未被删除。';
    } catch (_) {
      message = '云端已断开，但系统凭据删除失败，请解锁设备后重试。';
    } finally {
      _finish();
    }
  }

  void schedule({bool localOnly = false}) {
    if (_closed || !_started) return;
    localSchedule.changed();
    if (!localOnly) cloudSchedule.changed();
  }

  // The system file picker may resume the app while a restore is pending.
  // Suppress that automatic sync without changing the user's preferences.
  Future<T> withBackup<T>(Future<T> Function() operation) async {
    await initialize();
    check(!busy && !_closed, '请等待当前任务完成');
    busy = managingBackup = true;
    notifyListeners();
    try {
      return await operation();
    } finally {
      managingBackup = false;
      _finish();
    }
  }

  void cancelBookTransfer() {
    _cancelled = true;
    _transfer?.close();
  }

  Future<void> _pauseFor(VaultFailure error, {bool notify = true}) async {
    paused = true;
    _timer?.cancel();
    needsPassword = error is VaultUnlockFailure;
    message = '自动同步已暂停。${error.reason}';
    await _persist();
    if (notify) onPaused?.call(message);
  }

  Future<T> _versions<T>(Future<T> Function(Vault, Directory) run) =>
      withBackup(() async {
        check(unlocked, '请先解锁云端书库');
        final access = _access!;
        try {
          final root = await getAnxDocumentDir();
          final store = _transfer = openVaultStore(
            access.account,
            await access.token(),
          );
          return await run(
            Vault(store, _journal(root, access.account), access.cipher.call),
            root,
          );
        } on VaultFailure catch (e) {
          if (e is VaultUnlockFailure ||
              e is VaultRecordFailure ||
              e is StorageAuthorizationFailure) {
            await _pauseFor(e);
          }
          rethrow;
        } finally {
          _transfer?.close();
          _transfer = null;
        }
      });

  Future<CloudHistory> versions() => _versions((vault, _) => vault.history());

  Future<void> setRetention(BackupRetention policy) =>
      _versions((vault, _) async {
        await vault.run(retention: policy, requireExisting: true);
      });

  Future<int> recoverVersion(String id, ConfirmRecovery confirm) =>
      _versions((vault, root) async {
        final snapshot = await captureLibrary(
          await DBHelper().database,
          getFileDir(path: root.path),
          covers: getCoverDir(path: root.path),
        );
        final count = await vault.recover(id, snapshot, confirm);
        if (count > 0) {
          LibraryFiles.instance.invalidate();
          onSynced?.call();
          schedule();
        }
        return count;
      });

  Future<void> transferBook(
    Book book,
    BookAction action, {
    BookProgress? progress,
  }) async {
    await initialize();
    await _syncDone?.future;
    check(!_closed && !busy, '请等待当前操作完成');
    check(unlocked, '请先在同步设置中解锁书库');
    final access = _access!;
    busy = true;
    _cancelled = false;
    notifyListeners();
    try {
      final root = await getAnxDocumentDir();
      final books = getFileDir(path: root.path);
      final store = _transfer = openVaultStore(
        access.account,
        await access.token(),
      );
      final vault = Vault(
        store,
        _journal(root, access.account),
        access.cipher.call,
      );
      Future<void> checkCurrent() async {
        final db = await DBHelper().database;
        final rows = await db.query(
          'tb_books',
          columns: ['id'],
          where: 'file_path = ? AND is_deleted = 0',
          whereArgs: [book.filePath],
        );
        check(
          rows.length == 1 && rows.single['id'] == book.id,
          '书架记录已改变，请刷新后重试',
        );
        check(!_cancelled && !_closed, '操作已取消');
      }

      await checkCurrent();
      if (action == BookAction.download) {
        await vault.downloadBook(
          books,
          book.filePath,
          checkCurrent: checkCurrent,
          progress: (done, total) {
            check(!_cancelled && !_closed, '下载已暂停');
            progress?.call(done, total);
          },
        );
        schedule(localOnly: true);
      } else {
        await vault.removeLocalBook(
          books,
          book.filePath,
          checkCurrent: checkCurrent,
          verifyRemote: action == BookAction.removeVerified,
        );
      }
    } on VaultFailure catch (e) {
      if (e is VaultUnlockFailure ||
          e is VaultRecordFailure ||
          e is StorageAuthorizationFailure) {
        // The transfer UI already displays the error.
        await _pauseFor(e, notify: false);
      }
      rethrow;
    } finally {
      _transfer?.close();
      _transfer = null;
      LibraryFiles.instance.invalidate(book.fileFullPath);
      _finish();
    }
  }

  void _retry() {
    if (_closed || !auto || !unlocked || _deferredSync) return;
    const delays = [5, 30, 120];
    if (_retries >= delays.length) return;
    final seconds = delays[_retries++];
    message += ' $seconds 秒后自动重试。';
    _timer?.cancel();
    _timer = Timer(Duration(seconds: seconds), () {
      if (busy) {
        _deferredSync = true;
      } else {
        unawaited(synchronize(automatic: true));
      }
    });
  }

  Future<bool> synchronize({
    bool automatic = false,
    VaultAccount? endpoint,
    String? appToken,
    String? password,
    ConfirmWebDavHttp? confirmHttp,
  }) async {
    await initialize();
    if (busy || _closed || (automatic && (!auto || !unlocked))) return false;
    final old = _access;
    final target = endpoint ?? old?.account;
    if (target == null) return false;
    final same = old != null && old.account == target;
    if (password == null && !hasMaster) return false;
    // A successful connection binds its credentials to this exact address
    // and user. Reuse that decision only for the authenticated account.
    if (target.backend == VaultBackend.webdav && (!same || appToken != null)) {
      final Uri root;
      try {
        root = DavStore.validatedRoot(target.address, target.user);
      } on VaultFailure catch (e) {
        message = e.reason;
        notifyListeners();
        return false;
      }
      if (root.isScheme('http')) {
        if (automatic || await confirmHttp?.call(root.origin) != true) {
          return false;
        }
        if (_closed || busy || _access != old) return false;
      }
    }
    if (!automatic) _retries = 0;
    _timer?.cancel();
    cloudSchedule.begin();
    _deferredSync = false;
    busy = true;
    _syncDone = Completer<void>();
    message = '正在验证并同步…';
    SyncDiagnostics.record(SyncStage.start);
    notifyListeners();
    PasswordCipher? candidate;
    var completed = false;
    try {
      final token = appToken ?? (same ? await old.token() : '');
      check(token.isNotEmpty, '请填写云存储访问凭据');
      if (password != null) {
        candidate = PasswordCipher(password);
        if (library?.configured == true) {
          SyncDiagnostics.record(SyncStage.verifyLibraryKey);
          await library!.verify(candidate);
        }
      } else if (!same || !unlocked) {
        candidate = master.fork();
      }
      final cipher = candidate ?? old!.cipher;
      final result = await runner(
        target,
        token,
        cipher,
        same && candidate != null ? old.cipher : null,
        same,
      );
      if (_closed) return false;
      if (result.version == 0) {
        message = '书库为空，尚无可验证的数据。添加书籍后再同步，暂未保存凭据。';
        return false;
      }
      final replacing = candidate != null;
      if (replacing || appToken != null) {
        if (replacing) await library?.bind(cipher);
        cipher.forgetPassword();
        final access = await _Access.create(target, cipher, token);
        if (replacing) _master?.dispose();
        _master = cipher;
        _access = access;
        candidate = null;
      }
      paused = false;
      needsPassword = false;
      _retries = 0;
      message = result.conflicts == 0
          ? '同步完成'
          : '同步完成，有 ${result.conflicts} 处冲突，已保留各版本。';
      if (result.missingCovers > 0) {
        message += ' 有 ${result.missingCovers} 张封面暂未同步，下次同步会重试。';
      }
      if (replacing || appToken != null) await _persist();
      if (result.digest != _lastCloudDigest) {
        _lastCloudDigest = result.digest;
        schedule(localOnly: true);
      }
      onSynced?.call();
      completed = true;
      return true;
    } on VaultFailure catch (e) {
      SyncDiagnostics.record(switch (e) {
        VaultUnlockFailure() => SyncStage.unlockFailed,
        VaultRetry() => SyncStage.retry,
        VaultHistoryFailure() => SyncStage.historyFailed,
        VaultRecordFailure() => SyncStage.invalidRecord,
        StorageAuthorizationFailure() => SyncStage.auth,
        _ => SyncStage.checkFailed,
      });
      message = e.reason;
      if (e is VaultUnlockFailure) needsPassword = true;
      // A rejected replacement credential says nothing about the one that
      // is still active. Only pause for failures of the saved credential.
      if (same &&
          ((e is VaultUnlockFailure && candidate == null) ||
              (e is StorageAuthorizationFailure && appToken == null) ||
              e is VaultRecordFailure)) {
        await _pauseFor(e);
      } else if (automatic && e is VaultRetry) {
        _retry();
      }
    } catch (e) {
      SyncDiagnostics.record(switch (e) {
        HandshakeException() => SyncStage.tls,
        TimeoutException() => SyncStage.timeout,
        SocketException() => SyncStage.connection,
        FileSystemException() => SyncStage.localFiles,
        _ => SyncStage.transport,
      });
      message = switch (e) {
        HandshakeException() => 'HTTPS 证书校验或 TLS 握手失败，请检查服务地址和系统时间。',
        TimeoutException() => '云端请求超时，请稍后重试。',
        SocketException() => '无法连接云端，请检查网络和服务地址。',
        FileSystemException() => '读写本机书库失败，请检查文件权限及可用空间。',
        _ => '同步未完成，请检查网络和 ${target.backend.label} 设置后重试。',
      };
      if (automatic &&
          (e is SocketException ||
              e is TimeoutException ||
              e is HttpException)) {
        _retry();
      }
    } finally {
      SyncDiagnostics.record(completed ? SyncStage.complete : SyncStage.failed);
      cloudSchedule.finish(completed);
      candidate?.dispose();
      _syncDone?.complete();
      _syncDone = null;
      _finish();
    }
    return false;
  }

  @override
  void dispose() {
    _closed = true;
    localSchedule.dispose();
    cloudSchedule.dispose();
    cancelBookTransfer();
    _timer?.cancel();
    _master?.dispose();
    _master = null;
    _access = null;
    onSynced = null;
    onPaused = null;
    super.dispose();
  }
}
