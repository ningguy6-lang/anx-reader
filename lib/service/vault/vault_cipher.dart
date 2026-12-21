import 'dart:typed_data';

import 'package:sodium/sodium.dart';

/// XChaCha20-Poly1305-IETF, combined ciphertext and 16-byte tag.
class VaultCipher {
  static const backend = 'libsodium';
  final Sodium _sodium;
  final SecureKey _key;
  VaultCipher._(this._sodium, this._key);
  VaultCipher copy() => VaultCipher._(_sodium, _key.copy());

  // Stable, domain-separated keys for this library only. The ids below are
  // part of the format and must never be renumbered.
  VaultCipher forLibrary(LibraryPurpose purpose) => VaultCipher._(
    _sodium,
    _sodium.crypto.kdf.deriveFromKey(
      masterKey: _key,
      context: 'ANXLib01',
      subkeyId: BigInt.from(purpose.id),
      subkeyLen: 32,
    ),
  );

  static Future<VaultCipher> create(Uint8List key) async {
    if (key.length != 32) throw ArgumentError('Invalid key length');
    final sodium = await SodiumInit.init();
    return VaultCipher._(sodium, sodium.secureCopy(key));
  }

  static Future<VaultCipher> temporary() async {
    final sodium = await SodiumInit.init();
    return VaultCipher._(sodium, sodium.secureRandom(32));
  }

  /// Sodium owns and disposes the transferred secure buffers in the worker.
  static Future<T> isolated<T>(
    List<VaultCipher> ciphers,
    Future<T> Function(List<VaultCipher>) task,
  ) async {
    final sodium = await SodiumInit.init();
    return sodium.runIsolated<T>((keys, _) async {
      final worker = await SodiumInit.init();
      return task([for (final key in keys) VaultCipher._(worker, key)]);
    }, secureKeys: [for (final cipher in ciphers) cipher._key]);
  }

  Future<List<int>> call(
    bool encrypt,
    List<int> bytes,
    Uint8List nonce,
    Uint8List aad,
  ) async => transform(encrypt, bytes, nonce, aad);

  Uint8List transform(
    bool encrypt,
    List<int> bytes,
    Uint8List nonce,
    Uint8List aad,
  ) {
    final cipher = _sodium.crypto.aeadXChaCha20Poly1305IETF;
    final data = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
    return encrypt
        ? cipher.encrypt(
            message: data,
            nonce: nonce,
            key: _key,
            additionalData: aad,
          )
        : cipher.decrypt(
            cipherText: data,
            nonce: nonce,
            key: _key,
            additionalData: aad,
          );
  }

  // Only for the protected device record and SQLCipher. Wipe after use.
  Uint8List copyForDevice() => _key.extractBytes();

  void dispose() => _key.dispose();
}

enum LibraryPurpose {
  database(1),
  books(2),
  covers(3),
  history(4);

  const LibraryPurpose(this.id);
  final int id;
}
