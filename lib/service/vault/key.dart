import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:sodium/sodium_sumo.dart';

import 'common.dart';
import 'vault_cipher.dart';

// Transcription checksum only. Entropy comes from the OS random generator.
String _encode(Uint8List key) {
  final checkBytes = sha256
      .convert([...utf8.encode('anx-key-v1'), ...key])
      .bytes
      .take(5);
  return 'anx1-${base64Url.encode([...key, ...checkBytes]).replaceAll('=', '')}';
}

String generateVaultKey() => _encode(randomBytes(32));
Uint8List parseVaultKey(String text) {
  check(RegExp(r'^anx1-[A-Za-z0-9_-]{50}$').hasMatch(text), '此书库需要原先生成的完整密钥');
  final decoded = base64Url.decode('${text.substring(5)}==');
  final key = decoded.sublist(0, 32);
  decoded.fillRange(0, decoded.length, 0);
  check(_encode(key) == text, '密钥校验码错误，请核对离线副本');
  return key;
}

const minPasswordLength = 12;
const maxPasswordLength = 128;

final _outsideVisibleAscii = RegExp(r'[^\x21-\x7E]');

// Reject the entire edit. Dropping individual characters from a pasted
// password could silently change the secret used to create a vault.
String? passwordEditError(String input) {
  if (input.length > maxPasswordLength) return '加密密码最多允许 128 个字符';
  if (_outsideVisibleAscii.hasMatch(input)) {
    return '仅限英文字母、数字和英文半角符号，不能含空格';
  }
  return null;
}

String? passwordError(String input) {
  final error = passwordEditError(input);
  if (error != null) return error;
  if (input.length < minPasswordLength) return '加密密码至少需要 12 个字符';
  return null;
}

// Keep the KDF profile fixed across devices. Never accept work factors from
// WebDAV. Isolate.run keeps Argon2's memory-hard operation off the UI thread.
Future<Uint8List> _derive(String password, Uint8List salt) =>
    Isolate.run(() async {
      final sodium = await SodiumSumoInit.init();
      final bytes = utf8.encode(password);
      SecureKey? key;
      try {
        key = sodium.crypto.pwhash.callRaw(
          outLen: 32,
          password: Int8List.sublistView(bytes),
          salt: salt,
          opsLimit: 3,
          memLimit: 64 * 1024 * 1024,
          alg: CryptoPwhashAlgorithm.argon2id13,
        );
        return key.extractBytes();
      } finally {
        bytes.fillRange(0, bytes.length, 0);
        key?.dispose();
      }
    });

class VaultUnlockFailure extends VaultFailure {
  VaultUnlockFailure([super.reason = '当前密钥无法验证这份加密数据。']) : missingKey = false;

  // Cached keys can be valid for this device but lack a key for a new
  // cloud branch. No authentication attempt has failed in that case.
  VaultUnlockFailure.missingKey([String location = '这份加密数据'])
    : missingKey = true,
      super('本机缺少解锁$location所需的密钥。请重新输入书库主密码。');

  final bool missingKey;

  VaultUnlockFailure at(String location, String hint) => missingKey
      ? VaultUnlockFailure.missingKey(location)
      : VaultUnlockFailure('$location未通过验证。$hint');
}

/// Password envelopes carry a version and public salt after Vault's nonce.
/// Reuse an authenticated salt for new writes. Concurrent first uploads can
/// have different salts, so read each branch using its own header.
class PasswordCipher {
  static const _version = [0x41, 0x4e, 0x50, 0x01];
  static const _saltLength = 16;
  static bool hasHeader(List<int> bytes, {int offset = 0}) =>
      bytes.length >= offset + _version.length &&
      same(bytes.sublist(offset, offset + _version.length), _version);
  String? _password;
  final _keys = <String, VaultCipher>{};
  final _verifiedBranches = <String>{};
  Uint8List? _writeSalt;

  PasswordCipher(String password) : _password = password {
    final error = passwordError(password);
    if (error != null) throw VaultFailure(error);
  }

  PasswordCipher._saved();

  /// Run archive work with already verified keys only. No password or
  /// base64-encoded copy of the keyring travels through an isolate message.
  static Future<T> isolated<T>(
    PasswordCipher? master,
    List<VaultCipher> extra,
    Future<T> Function(PasswordCipher?, List<VaultCipher>) task,
  ) {
    final ids = master?._keys.keys.toList() ?? const <String>[];
    final salt = master?._writeSalt;
    if (master != null && salt == null) throw VaultUnlockFailure();
    return VaultCipher.isolated([...?master?._keys.values, ...extra], (
      keys,
    ) async {
      final worker = salt == null
          ? null
          : (PasswordCipher._saved().._writeSalt = salt);
      for (var i = 0; i < ids.length; i++) {
        worker!._keys[ids[i]] = keys[i];
      }
      return task(worker, keys.sublist(ids.length));
    });
  }

  /// Share the verified keyring without retaining the password or exposing
  /// key bytes. New endpoints are validated on a fork before replacing it.
  PasswordCipher fork() {
    final result = PasswordCipher._saved().._writeSalt = _writeSalt;
    result._verifiedBranches.addAll(_verifiedBranches);
    for (final entry in _keys.entries) {
      result._keys[entry.key] = entry.value.copy();
    }
    return result;
  }

  /// Only include branches actually authenticated by this keyring. A failed
  /// cloud read must never add work to subsequent offline unlocks.
  Iterable<String> get verifiedBranches => _verifiedBranches;

  /// Called only after the marker and its embedded salt hints are authenticated.
  /// Bound the number of sequential Argon2 operations at startup. Other branches
  /// can still be opened by entering the same password when first encountered.
  static const maxBranchHints = 4;

  Future<void> prepareBranches(List<String> hints) async {
    check(hints.length <= maxBranchHints);
    if (_password == null) return;
    for (final id in hints) {
      final salt = id == 'original' ? null : base64.decode(id);
      check(salt == null || salt.length == _saltLength);
      await _key(salt);
    }
  }

  // A saved keyring may contain several valid roots. The one authenticating
  // this device's marker must also be the one used for its file and DB keys.
  Future<List<int>> openMarker(
    bool encrypt,
    List<int> bytes,
    Uint8List nonce,
    Uint8List aad,
  ) async {
    final end = _version.length + _saltLength;
    check(
      !encrypt && bytes.length >= end && hasHeader(bytes),
      '本机书库密钥记录格式异常，请保留本机书库文件。',
    );
    if (_writeSalt != null &&
        !same(_writeSalt!, bytes.sublist(_version.length, end))) {
      throw VaultUnlockFailure();
    }
    return call(false, bytes, nonce, aad);
  }

  VaultCipher forLibrary(LibraryPurpose purpose) {
    final salt = _writeSalt;
    final root = salt == null ? null : _keys[base64.encode(salt)];
    if (root == null) throw VaultUnlockFailure();
    return root.forLibrary(purpose);
  }

  // Drop the original password immediately after a successful first sync.
  void forgetPassword() => _password = null;

  Map<String, dynamic> deviceKeys() {
    final salt = _writeSalt;
    if (salt == null || _keys.isEmpty) throw VaultUnlockFailure();
    final keys = <String, String>{};
    for (final entry in _keys.entries) {
      final bytes = entry.value.copyForDevice();
      try {
        keys[entry.key] = base64.encode(bytes);
      } finally {
        bytes.fillRange(0, bytes.length, 0);
      }
    }
    return {'salt': base64.encode(salt), 'keys': keys};
  }

  static Future<PasswordCipher> restore(Map<String, dynamic> data) async {
    final result = PasswordCipher._saved();
    try {
      final salt = base64.decode(data['salt'] as String);
      check(salt.length == _saltLength);
      result._writeSalt = salt;
      final entries = data['keys'] as Map<String, dynamic>;
      for (final entry in entries.entries) {
        check(
          entry.key == 'original' ||
              base64.decode(entry.key).length == _saltLength,
        );
        final bytes = base64.decode(entry.value as String);
        try {
          result._keys[entry.key] = await VaultCipher.create(bytes);
        } finally {
          bytes.fillRange(0, bytes.length, 0);
        }
      }
      check(result._keys.containsKey(base64.encode(salt)));
      return result;
    } catch (_) {
      result.dispose();
      rethrow;
    }
  }

  Future<VaultCipher> _key(Uint8List? salt) async {
    final id = salt == null ? 'original' : base64.encode(salt);
    final cached = _keys[id];
    if (cached != null) return cached;
    final password = _password;
    if (password == null) throw VaultUnlockFailure.missingKey();
    if (salt == null && !password.startsWith('anx1-')) {
      throw VaultUnlockFailure('缺少密码加密标识。如果是旧版书库，请使用原先生成的完整密钥。');
    }
    // Only existing headerless objects need the original generated root key.
    try {
      final bytes = salt == null
          ? parseVaultKey(password)
          : await _derive(password, salt);
      try {
        return _keys[id] = await VaultCipher.create(bytes);
      } finally {
        bytes.fillRange(0, bytes.length, 0);
      }
    } on VaultFailure {
      rethrow;
    } catch (_) {
      throw VaultFailure('本机无法生成书库密钥。请检查可用内存和应用安装是否完整。');
    }
  }

  Future<List<int>> call(
    bool encrypt,
    List<int> bytes,
    Uint8List nonce,
    Uint8List aad,
  ) async {
    final headerSize = _version.length + _saltLength;
    try {
      if (!encrypt && !hasHeader(bytes)) {
        final result = await (await _key(null)).call(false, bytes, nonce, aad);
        _verifiedBranches.add('original');
        return result;
      }
      check(encrypt || bytes.length >= headerSize + 16, '密文不完整');
      final salt = encrypt
          ? (_writeSalt ?? randomBytes(_saltLength))
          : Uint8List.fromList(bytes.sublist(_version.length, headerSize));
      final header = [..._version, ...salt];
      final key = await _key(salt);
      final result = await key.call(
        encrypt,
        encrypt ? bytes : bytes.sublist(headerSize),
        nonce,
        Uint8List.fromList([...header, ...aad]),
      );
      _writeSalt ??= salt;
      if (!encrypt) {
        if (!same(_writeSalt!, salt)) {
          _verifiedBranches.add(base64.encode(salt));
        }
        return result;
      }
      return Uint8List(headerSize + result.length)
        ..setAll(0, header)
        ..setAll(headerSize, result);
    } on SodiumException {
      if (encrypt) throw VaultFailure('本机加密书库数据失败，请检查可用内存后重试。');
      throw VaultUnlockFailure();
    }
  }

  void dispose() {
    forgetPassword();
    _writeSalt = null;
    for (final key in _keys.values) {
      key.dispose();
    }
    _keys.clear();
    _verifiedBranches.clear();
  }
}
