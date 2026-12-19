import 'dart:convert';

import 'package:anx_reader/models/ai_provider.dart';
import 'package:anx_reader/service/vault/device_store.dart';

/// Keep credentials separate from exportable preferences. A changed URL or
/// protocol must never inherit the key of a different endpoint.
class CustomAiKeys {
  CustomAiKeys(this._store);
  static CustomAiKeys device = CustomAiKeys(const SystemDeviceStore.ai());

  final DeviceStore _store;
  Map<String, dynamic>? _records;
  bool _writing = false;

  Future<void> _load() async {
    if (_records != null) return;
    final json = await _store.read();
    _records = json == null ? {} : jsonDecode(json) as Map<String, dynamic>;
  }

  Future<void> restoreIfNeeded(List<dynamic> providers) async {
    if (!providers.any(
      (p) =>
          p is Map && p['id'] is String && isCustomAiProfile(p['id'] as String),
    )) {
      return;
    }
    try {
      await _load();
    } catch (_) {
      // The keyring may be locked. Keep profiles visible but unable to send.
      // A deliberate save retries the read before making any changes.
    }
  }

  AiProvider attach(AiProvider provider) {
    if (!isCustomAiProfile(provider.id)) return provider;
    final record = _records?[provider.id];
    if (record is Map &&
        record['url'] == provider.url &&
        record['protocol'] == provider.protocol.code &&
        record['keys'] is List) {
      try {
        final keys = (record['keys'] as List)
            .map((k) => AiApiKey.fromJson(k as Map<String, dynamic>))
            .toList();
        return provider.copyWith(apiKeys: keys);
      } catch (_) {
        // Ignore a malformed entry without discarding other accounts.
      }
    }
    return provider.copyWith(apiKeys: const []);
  }

  Future<void> save(AiProvider provider) => _change(provider.id, {
    'url': provider.url,
    'protocol': provider.protocol.code,
    'keys': provider.apiKeys.map((key) => key.toJson()).toList(),
  });

  Future<void> remove(String id) => _change(id, null);

  Future<void> _change(String id, Map<String, dynamic>? record) async {
    if (!isCustomAiProfile(id) || _writing) throw StateError('无法更新密钥');
    _writing = true;
    try {
      await _load();
      final next = {..._records!};
      if (record == null) {
        if (!next.containsKey(id)) return;
        next.remove(id);
      } else {
        // Renaming a profile or changing models doesn't require a Keychain write.
        if (jsonEncode(next[id]) == jsonEncode(record)) return;
        next[id] = record;
      }
      if (next.isEmpty) {
        await _store.delete();
      } else {
        await _store.write(jsonEncode(next));
      }
      _records = next;
    } finally {
      _writing = false;
    }
  }
}
