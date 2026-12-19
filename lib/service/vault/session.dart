import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../dao/database.dart';
import '../../models/book.dart';
import '../../utils/get_path/get_base_path.dart';
import 'account.dart';
import 'book_object.dart';
import 'cloud_store.dart';
import 'device_store.dart';
import 'key.dart';
import 'library.dart';
import 'transport.dart';
import 'vault.dart';

export 'account.dart';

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
) async {
  final store = openVaultStore(account, token);
  try {
    final root = await getAnxDocumentDir();
    final snapshot = await captureLibrary(
      await DBHelper().database,
      getFileDir(path: root.path),
      covers: getCoverDir(path: root.path),
    );
    return await Vault(store, _journal(root, account), cipher.call).run(
      snapshot: snapshot,
      previousLocal: previous?.call,
      requireExisting: requireExisting,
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
    final bytes = base64.decode(sealed);
    final plain = await cipher.call(
      false,
      bytes.sublist(24),
      Uint8List.sublistView(bytes, 0, 24),
      _aad(account),
    );
    try {
      return utf8.decode(plain);
    } finally {
      plain.fillRange(0, plain.length, 0);
    }
  }

  String encode(bool paused, bool auto, String reason) => jsonEncode({
    'version': 1,
    ...account.toJson(),
    'access': sealed,
    'derived': cipher.deviceKeys(),
    'paused': paused,
    if (paused) 'pauseReason': reason,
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
  VaultSession(this._store, {this.runner = _sync});
  static final device = VaultSession(SystemDeviceStore());
  final DeviceStore _store;
  final SyncRunner runner;
  _Access? _access;
  Timer? _timer;
  int _retries = 0;
  Completer<void>? _syncDone;
  HttpStore? _transfer;
  bool _cancelled = false;
  bool _deferredSync = false;
  Future<void>? _loading;
  bool _closed = false;
  bool busy = false, remember = true, paused = false, auto = true;
  bool _stored = false;
  String message = '';
  static const reenter = '自动同步已暂停。书库密码可能已更换或数据校验失败，请在同步设置中重新输入加密密码。';
  VaultAccount? get account => _access?.account;
  bool get unlocked => _access != null && !paused;
  bool get canClear => _access != null || _stored;
  VoidCallback? onSynced;
  ValueChanged<String>? onPaused;

  Future<void> initialize() => _loading ??= _restore();
  Future<void> _restore() async {
    busy = true;
    try {
      final record = await _store.read();
      if (record == null) return;
      final data = jsonDecode(record) as Json;
      if (data['remember'] == false) {
        remember = false;
        auto = data['auto'] == true;
        return;
      }
      final access = await _Access.decode(record);
      if (_closed) {
        access.cipher.dispose();
        return;
      }
      _access = access;
      _stored = true;
      paused = data['paused'] == true;
      auto = data['auto'] == true;
      if (paused) {
        message = data['pauseReason'] as String? ?? reenter;
        onPaused?.call(message);
      }
    } catch (_) {
      _stored = true;
      paused = true;
      message = '无法读取本机安全存储，请解锁设备后重试，或清除本机凭据。';
    } finally {
      _finish();
    }
  }

  void _finish() {
    busy = false;
    if (_deferredSync) {
      _deferredSync = false;
      schedule();
    }
    if (!_closed) notifyListeners();
  }

  Future<void> _persist() async {
    final access = _access;
    if (!remember || access == null) return;
    try {
      await _store.write(access.encode(paused, auto, message));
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
      if (!value && _stored) {
        await _store.delete();
        _stored = false;
      }
      if (value && _access == null) await _store.delete();
      remember = value;
      message = '';
      if (value) {
        await _persist();
      } else {
        await _saveOptOut();
      }
    } catch (_) {
      message = '无法清除系统保存的凭据，请解锁系统安全存储后重试。';
    } finally {
      _finish();
    }
  }

  Future<void> setAuto(bool value) async {
    await initialize();
    if (busy || _closed) return;
    busy = true;
    auto = value;
    _timer?.cancel();
    if (remember) {
      await _persist();
    } else {
      await _saveOptOut();
    }
    _finish();
  }

  Future<void> lock() async {
    await initialize();
    if (busy || _closed) return;
    busy = true;
    _timer?.cancel();
    _access?.cipher.dispose();
    _access = null;
    paused = true;
    notifyListeners();
    try {
      if (_stored) await _store.delete();
      _stored = false;
      message = '已锁定并清除本机密钥。书库和云端数据未被删除。';
    } catch (_) {
      message = '内存密钥已清除，但系统凭据删除失败，请解锁设备后重试。';
    } finally {
      _finish();
    }
  }

  void schedule() {
    if (_closed || paused || !auto || !unlocked) return;
    _timer?.cancel();
    if (busy) {
      _deferredSync = true;
      return;
    }
    _retries = 0;
    _timer = Timer(const Duration(seconds: 3), () {
      if (busy) {
        _deferredSync = true;
      } else {
        unawaited(synchronize(automatic: true));
      }
    });
  }

  void cancelBookTransfer() {
    _cancelled = true;
    _transfer?.close();
  }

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
      } else {
        await vault.removeLocalBook(
          books,
          book.filePath,
          checkCurrent: checkCurrent,
          verifyRemote: action == BookAction.removeVerified,
        );
      }
    } on VaultUnlockFailure {
      paused = true;
      _timer?.cancel();
      message = reenter;
      await _persist();
      throw VaultFailure(message);
    } on StorageAuthorizationFailure catch (e) {
      paused = true;
      _timer?.cancel();
      message = e.reason;
      await _persist();
      rethrow;
    } finally {
      _transfer?.close();
      _transfer = null;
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
  }) async {
    await initialize();
    if (busy || _closed || (automatic && (!auto || !unlocked))) return false;
    if (!automatic) _retries = 0;
    _timer?.cancel();
    final old = _access;
    final target = endpoint ?? old?.account;
    if (target == null) return false;
    final same = old != null && old.account == target;
    if (password == null && (!unlocked || !same)) return false;
    busy = true;
    _syncDone = Completer<void>();
    message = '正在验证并同步…';
    notifyListeners();
    PasswordCipher? candidate;
    try {
      final token = appToken ?? (same ? await old.token() : '');
      check(token.isNotEmpty, '请填写云存储访问凭据');
      if (password != null) candidate = PasswordCipher(password);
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
        cipher.forgetPassword();
        final access = await _Access.create(target, cipher, token);
        if (replacing) old?.cipher.dispose();
        _access = access;
        candidate = null;
      }
      paused = false;
      _retries = 0;
      message = result.conflicts == 0
          ? '同步完成'
          : '同步完成，有 ${result.conflicts} 处冲突，已保留各版本。';
      if (result.missingCovers > 0) {
        message += ' 有 ${result.missingCovers} 张封面暂未同步，下次同步会重试。';
      }
      if (replacing || appToken != null) await _persist();
      onSynced?.call();
      return true;
    } on VaultUnlockFailure catch (e) {
      if (same && candidate == null) {
        paused = true;
        _timer?.cancel();
        message = reenter;
        await _persist();
        onPaused?.call(message);
      } else {
        message = e.reason;
      }
    } on VaultFailure catch (e) {
      message = e.reason;
      // A rejected replacement credential says nothing about the one that
      // is still active. Only pause for failures of the saved credential.
      if (same &&
          ((e is StorageAuthorizationFailure && appToken == null) ||
              e is VaultHistoryFailure)) {
        paused = true;
        await _persist();
        onPaused?.call('自动同步已暂停。$message');
      } else if (automatic && e is VaultRetry) {
        _retry();
      }
    } catch (e) {
      message = '同步未完成，请检查网络和 ${target.backend.label} 设置后重试。';
      if (automatic &&
          (e is SocketException ||
              e is TimeoutException ||
              e is HttpException)) {
        _retry();
      }
    } finally {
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
    cancelBookTransfer();
    _timer?.cancel();
    _access?.cipher.dispose();
    _access = null;
    onSynced = null;
    onPaused = null;
    super.dispose();
  }
}
