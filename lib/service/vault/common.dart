import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

// Shared by the offline content store and cloud transports. Keep this layer
// independent of network clients, platform channels and the application UI.
final _random = Random.secure();
Uint8List randomBytes(int n) =>
    Uint8List.fromList(List.generate(n, (_) => _random.nextInt(256)));
String token() => base64Url.encode(randomBytes(18));
final validId = RegExp(r'^[A-Za-z0-9_-]{24}$');
void check(bool ok, [String reason = '校验失败，未确认本次同步']) {
  if (!ok) throw VaultFailure(reason);
}

class VaultFailure implements Exception {
  final String reason;
  VaultFailure(this.reason);
}

bool same(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
