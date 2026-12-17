import 'dart:typed_data';

import 'package:sodium/sodium.dart';

/// XChaCha20-Poly1305-IETF, combined ciphertext and 16-byte tag.
class VaultCipher {
  static const backend = 'libsodium';
  final Sodium _sodium;
  final SecureKey _key;
  VaultCipher._(this._sodium, this._key);
  static Future<VaultCipher> create(Uint8List key) async {
    if (key.length != 32) throw ArgumentError('Invalid key length');
    final sodium = await SodiumInit.init();
    return VaultCipher._(sodium, sodium.secureCopy(key));
  }

  Future<List<int>> call(
    bool encrypt,
    List<int> bytes,
    Uint8List nonce,
    Uint8List aad,
  ) async {
    final cipher = _sodium.crypto.aeadXChaCha20Poly1305IETF;
    final data = Uint8List.fromList(bytes);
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

  // Only for the system-protected device record. The caller wipes the copy.
  Uint8List copyForDevice() => _key.extractBytes();

  void dispose() => _key.dispose();
}
