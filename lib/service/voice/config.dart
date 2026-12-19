import 'dart:convert';

import 'package:anx_reader/service/vault/device_store.dart';

enum SpeechProvider {
  doubao('豆包'),
  deepseek('DeepSeek');

  const SpeechProvider(this.label);
  final String label;
}

enum SpeechMode {
  recorded('录完转文字'),
  realtime('边说边转文字');

  const SpeechMode(this.label);
  final String label;
}

enum DoubaoFileMode {
  standard('标准版 2.0'),
  flash('极速版');

  const DoubaoFileMode(this.label);
  final String label;
}

typedef VoiceOverview = ({
  SpeechProvider provider,
  Set<SpeechProvider> saved,
  bool useDeepSeekChat,
  SpeechMode doubaoMode,
  DoubaoFileMode doubaoFileMode,
});

/// This record is stored separately from both the vault and the chat providers.
class VoiceConfig {
  const VoiceConfig({
    this.provider = SpeechProvider.deepseek,
    this.keys = const {},
    this.useDeepSeekChat = true,
    this.doubaoMode = SpeechMode.recorded,
    this.doubaoFileMode = DoubaoFileMode.standard,
  });

  final SpeechProvider provider;
  final Map<SpeechProvider, String> keys;
  final bool useDeepSeekChat;
  final SpeechMode doubaoMode;
  final DoubaoFileMode doubaoFileMode;

  bool get configured => validKey(keys[provider] ?? '');
  bool get realtime =>
      provider == SpeechProvider.doubao && doubaoMode == SpeechMode.realtime;
  bool get directChat =>
      configured && provider == SpeechProvider.deepseek && useDeepSeekChat;

  static const device = SystemDeviceStore.voice();

  // Only non-secret display state survives leaving a settings page.
  static final _overviews = Expando<VoiceOverview>();
  VoiceOverview get overview => (
    provider: provider,
    saved: Set<SpeechProvider>.unmodifiable(keys.keys),
    useDeepSeekChat: useDeepSeekChat,
    doubaoMode: doubaoMode,
    doubaoFileMode: doubaoFileMode,
  );
  static Future<VoiceOverview?> settings(
    DeviceStore store, {
    bool edit = false,
  }) async {
    if (!edit) {
      final presence = await SystemDeviceStore.settingsPresence(store);
      if (presence == true) return _overviews[store];
      if (presence == false) return const VoiceConfig().overview;
    }
    return (await load(store)).overview;
  }

  static Future<VoiceConfig> load([DeviceStore store = device]) async {
    final raw = await store.read();
    if (raw == null) {
      _overviews[store] = null;
      return const VoiceConfig();
    }
    final data = jsonDecode(raw) as Map<String, dynamic>;
    final keys = <SpeechProvider, String>{};
    for (final provider in SpeechProvider.values) {
      final key = data[provider.name];
      if (key is String && validKey(key)) keys[provider] = key;
    }
    final config = VoiceConfig(
      provider: SpeechProvider.values.byName(data['provider'] as String),
      keys: keys,
      useDeepSeekChat: data['direct'] == true,
      // The former file-picker preference never authorized live transmission.
      doubaoMode: data['doubaoMode'] == SpeechMode.realtime.name
          ? SpeechMode.realtime
          : SpeechMode.recorded,
      doubaoFileMode: data['doubaoFileMode'] == DoubaoFileMode.flash.name
          ? DoubaoFileMode.flash
          : DoubaoFileMode.standard,
    );
    _overviews[store] = config.overview;
    return config;
  }

  static bool validKey(String key) =>
      key.isNotEmpty &&
      key.length <= 2048 &&
      !key.codeUnits.any((unit) => unit < 33 || unit > 126);

  Future<void> save([DeviceStore store = device]) async {
    if (keys.isEmpty) {
      await store.delete();
      _overviews[store] = null;
      return;
    }
    if (!keys.values.every(validKey)) throw const FormatException();
    await store.write(
      jsonEncode({
        'provider': provider.name,
        'direct': useDeepSeekChat,
        'doubaoMode': doubaoMode.name,
        'doubaoFileMode': doubaoFileMode.name,
        for (final entry in keys.entries) entry.key.name: entry.value,
      }),
    );
    _overviews[store] = overview;
  }
}
