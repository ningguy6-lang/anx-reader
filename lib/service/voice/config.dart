import 'dart:convert';

import 'package:anx_reader/service/vault/device_store.dart';

enum SpeechProvider {
  doubao('豆包'),
  deepseek('DeepSeek');

  const SpeechProvider(this.label);
  final String label;
}

/// This record is stored separately from both the vault and the chat providers.
class VoiceConfig {
  const VoiceConfig({
    this.provider = SpeechProvider.deepseek,
    this.keys = const {},
    this.useDeepSeekChat = true,
  });

  final SpeechProvider provider;
  final Map<SpeechProvider, String> keys;
  final bool useDeepSeekChat;

  bool get configured => keys.containsKey(provider);
  bool get directChat =>
      configured && provider == SpeechProvider.deepseek && useDeepSeekChat;

  static const device = SystemDeviceStore.voice();

  static Future<VoiceConfig> load([DeviceStore store = device]) async {
    final raw = await store.read();
    if (raw == null) return const VoiceConfig();
    final data = jsonDecode(raw) as Map<String, dynamic>;
    final keys = <SpeechProvider, String>{};
    for (final provider in SpeechProvider.values) {
      final key = data[provider.name];
      if (key is String && validKey(key)) keys[provider] = key;
    }
    return VoiceConfig(
      provider: SpeechProvider.values.byName(data['provider'] as String),
      keys: keys,
      useDeepSeekChat: data['direct'] == true,
    );
  }

  static bool validKey(String key) =>
      key.isNotEmpty &&
      key.length <= 2048 &&
      !key.codeUnits.any((unit) => unit < 33 || unit > 126);

  Future<void> save([DeviceStore store = device]) async {
    if (keys.isEmpty) return store.delete();
    if (!keys.values.every(validKey)) throw const FormatException();
    await store.write(
      jsonEncode({
        'provider': provider.name,
        'direct': useDeepSeekChat,
        for (final entry in keys.entries) entry.key.name: entry.value,
      }),
    );
  }
}
