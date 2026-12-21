part of 'shared_preference_provider.dart';

mixin _VoicePreferences on _PreferencesBase {
  bool get showVoiceAssistant =>
      prefs.getBool('showVoiceAssistant') ??
      switch (defaultTargetPlatform) {
        TargetPlatform.macOS ||
        TargetPlatform.windows ||
        TargetPlatform.linux => false,
        _ => true,
      };

  set showVoiceAssistant(bool visible) {
    prefs.setBool('showVoiceAssistant', visible);
    notifyListeners();
  }

  String get _voiceShortcutKey => 'voiceShortcut.${defaultTargetPlatform.name}';

  VoiceShortcut? get voiceShortcut {
    final saved = prefs.get(_voiceShortcutKey);
    return VoiceShortcut.load(saved is String ? saved : null);
  }

  Future<void> saveVoiceShortcut(VoiceShortcut shortcut) async {
    final previous = voiceShortcut;
    if (previous == null || previous.code == shortcut.code) return;
    await shortcut.applyToHost();
    try {
      final saved = shortcut.code == VoiceShortcut.standard?.code
          ? await prefs.remove(_voiceShortcutKey)
          : await prefs.setString(_voiceShortcutKey, shortcut.code);
      if (!saved) throw StateError('Could not save voice shortcut');
    } catch (_) {
      await previous.applyToHost();
      await prefs.reload();
      rethrow;
    }
    notifyListeners();
  }

  set ttsVolume(double volume) {
    prefs.setDouble('ttsVolume', volume);
    notifyListeners();
  }

  double get ttsVolume {
    return prefs.getDouble('ttsVolume') ?? 1.0;
  }

  set ttsPitch(double pitch) {
    prefs.setDouble('ttsPitch', pitch);
    notifyListeners();
  }

  double get ttsPitch {
    return prefs.getDouble('ttsPitch') ?? 1.0;
  }

  set ttsRate(double rate) {
    prefs.setDouble('ttsRate', rate);
    notifyListeners();
  }

  double get ttsRate {
    return prefs.getDouble('ttsRate') ?? 0.6;
  }

  void setTtsVoiceModel(String serviceId, String shortName) {
    prefs.setString('ttsVoiceModel_$serviceId', shortName);
    notifyListeners();
  }

  void removeTtsVoiceModel(String serviceId) {
    prefs.remove('ttsVoiceModel_$serviceId');
    notifyListeners();
  }

  String getTtsVoiceModel(String serviceId) {
    return prefs.getString('ttsVoiceModel_$serviceId') ?? '';
  }

  bool get ttsAutoNextChapter => prefs.getBool('ttsAutoNextChapter') ?? true;

  Map<String, dynamic> get _roleModes {
    final raw = prefs.get(_ttsRoleModesKey);
    if (raw is String) {
      try {
        final modes = jsonDecode(raw);
        if (modes is Map<String, dynamic>) return modes;
      } on FormatException {
        // Invalid preferences must never enable extra network requests.
      }
    }
    return {};
  }

  TtsRoleMode ttsRoleMode(String serviceId) =>
      TtsRoleMode.values.asNameMap()[_roleModes[serviceId]] ?? TtsRoleMode.off;

  Future<bool> saveTtsRoleMode(String serviceId, TtsRoleMode mode) =>
      _storeText(
        _ttsRoleModesKey,
        jsonEncode({..._roleModes, serviceId: mode.name}),
      );

  set ttsAutoNextChapter(bool enabled) {
    prefs.setBool('ttsAutoNextChapter', enabled);
    notifyListeners();
  }

  set ttsService(String serviceId) {
    prefs.setString('ttsService', serviceId);
    notifyListeners();
  }

  String get ttsService {
    String? service = prefs.getString('ttsService');
    if (service != null) return service;

    // Migration/Fallback
    bool isSystem =
        prefs.getBool('isSystemTts') ??
        true; // Default to system if nothing set
    if (!isSystem) {
      // Check if there was an online service set
      String? online = prefs.getString('onlineTtsService');
      if (online != null) return online;
    }
    return 'system';
  }

  Map<String, dynamic> getOnlineTtsConfig(String serviceId) {
    String? json = prefs.getString('onlineTtsConfig_$serviceId');
    if (json == null) return {};
    try {
      return jsonDecode(json) as Map<String, dynamic>;
    } catch (e) {
      return {};
    }
  }

  Future<void> saveOnlineTtsConfig(
    String serviceId,
    Map<String, dynamic> config,
  ) async {
    await prefs.setString('onlineTtsConfig_$serviceId', jsonEncode(config));
    notifyListeners();
  }

  set isSystemTts(bool status) {
    prefs.setBool('isSystemTts', status);
    notifyListeners();
  }
}
