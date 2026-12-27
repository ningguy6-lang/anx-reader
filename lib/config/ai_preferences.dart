part of 'shared_preference_provider.dart';

mixin _AiPreferences on _PreferencesBase {
  AiPrivacy _aiPrivacy = const AiPrivacy.none();
  AiPrivacy get aiPrivacy => _aiPrivacy;
  bool _savingPrivacy = false;
  bool get savingPrivacy => _savingPrivacy;

  Future<bool> saveAiPrivacy(Set<AiData> allowed) =>
      _savePrivacy(_aiPrivacy.withAccess(allowed));

  Future<bool> savePromptGeneration(bool enable) =>
      _savePrivacy(_aiPrivacy.withPromptGeneration(enable));

  Future<bool> saveAiBookRule(AiData data, AiBookRule rule) =>
      _savePrivacy(_aiPrivacy.withRule(data, rule));

  Future<bool> saveAllAiSwitches(bool on) =>
      _savePrivacy(_aiPrivacy.withAllSwitches(on));

  /// A confirmation must not overwrite changes made while it was open.
  Future<bool> applyAiPrivacyPreset(
    AiPrivacyPreset preset, {
    required AiPrivacy expected,
  }) {
    if (_savingPrivacy || !identical(_aiPrivacy, expected)) {
      return Future.value(false);
    }
    if (expected.preset == preset) return Future.value(true);
    return _savePrivacy(expected.withPreset(preset));
  }

  Future<bool> _savePrivacy(AiPrivacy next) async {
    if (_savingPrivacy) return false;
    // Revoke synchronously. Never grant new access before a successful save,
    // or restore a revoked permission in memory if the write fails.
    // Keep the last saved rules while writing. A failed bulk enable must not
    // leave pending extra uses that a later category switch could activate.
    _aiPrivacy = _aiPrivacy.withAccess(
      next.allowed.where((data) => next.stillAllows(data, _aiPrivacy)),
    );
    _savingPrivacy = true;
    notifyListeners();
    try {
      var saved = false;
      try {
        saved = await prefs.setStringList(_aiPrivacyKey, next.toPreference());
      } catch (_) {
        // SharedPreferences may have updated its cache before failing.
      }
      if (saved) {
        _aiPrivacy = next;
      } else {
        try {
          await prefs.reload();
        } catch (_) {}
      }
      return saved;
    } finally {
      _savingPrivacy = false;
      notifyListeners();
    }
  }

  static const String _enabledAiToolsKey = 'enabledAiTools';
  static const String _userPromptsKey = 'userPrompts';
  set aiRpm(int rpm) {
    prefs.setInt('aiRpm', rpm);
    notifyListeners();
  }

  /// Maximum AI requests per minute across all AI features. 0 means unlimited.
  int get aiRpm {
    // Migrate from old fullTextTranslateRpm key if present
    final legacy = prefs.getInt('fullTextTranslateRpm');
    if (legacy != null) {
      prefs.setInt('aiRpm', legacy);
      prefs.remove('fullTextTranslateRpm');
      return legacy;
    }
    return prefs.getInt('aiRpm') ?? 0;
  }

  void saveAiConfig(String identifier, Map<String, String> config) {
    prefs.setString('aiConfig_$identifier', jsonEncode(config));
    notifyListeners();
  }

  Map<String, String> getAiConfig(String identifier) {
    String? aiConfigJson = prefs.getString('aiConfig_$identifier');
    if (aiConfigJson == null) {
      return {};
    }
    Map<String, dynamic> decoded = jsonDecode(aiConfigJson);
    return decoded.map((key, value) => MapEntry(key, value.toString()));
  }

  set selectedAiService(String identifier) {
    prefs.setString('selectedAiService', identifier);
    notifyListeners();
  }

  String get selectedAiService {
    return prefs.getString('selectedAiService') ?? 'openai';
  }

  // A single explicit choice, independent of the active chat. Credentials
  // and endpoint always come from the provider registry at request time.
  ({String providerId, String model})? get defaultImageModel {
    final saved = prefs.get('defaultImageModel');
    if (saved is! String) return null;
    try {
      final data = jsonDecode(saved);
      if (data case {'providerId': String id, 'model': String model}
          when id.trim().isNotEmpty && model.trim().isNotEmpty) {
        return (providerId: id, model: model);
      }
    } on FormatException {
      return null;
    }
    return null;
  }

  Future<bool> saveDefaultImageModel(
    ({String providerId, String model})? value,
  ) => _storeText(
    'defaultImageModel',
    value == null
        ? null
        : jsonEncode({'providerId': value.providerId, 'model': value.model}),
  );

  void deleteAiConfig(String identifier) {
    prefs.remove('aiConfig_$identifier');
    notifyListeners();
  }

  String _encodeAiProviders(List<dynamic> providers) {
    final jsonList = providers.map((p) {
      final raw = p is Map<String, dynamic>
          ? p
          : p.toJson() as Map<String, dynamic>;
      final id = raw['id'];
      if (id is String && isCustomAiProfile(id)) {
        return {...raw, 'apiKeys': <dynamic>[]};
      }
      return raw;
    }).toList();
    return jsonEncode(jsonList);
  }

  void saveAiProviders(List<dynamic> providers) {
    prefs.setString('aiProviders', _encodeAiProviders(providers));
    notifyListeners();
  }

  bool _savingChatChoice = false;

  /// Write the model before selecting its destination. Keep the existing
  /// keys and never persist device credentials with the provider list.
  Future<bool> saveChatChoice({
    required String providerId,
    required List<AiProvider>? updated,
    required bool Function() isCurrent,
  }) async {
    if (_savingChatChoice || !isCurrent()) return false;
    _savingChatChoice = true;
    try {
      final previous = prefs.getString('aiProviders');
      final encoded = updated == null ? null : _encodeAiProviders(updated);
      if (encoded != null && !await _storeText('aiProviders', encoded)) {
        return false;
      }
      if (isCurrent() &&
          (providerId == selectedAiService ||
              await _storeText('selectedAiService', providerId))) {
        return true;
      }
      // Restore only our own write. A newer edit takes precedence.
      if (encoded != null && prefs.getString('aiProviders') == encoded) {
        await _storeText('aiProviders', previous);
      }
      return false;
    } finally {
      _savingChatChoice = false;
    }
  }

  List<dynamic> getAiProviders() {
    String? jsonString = prefs.getString('aiProviders');
    if (jsonString == null) {
      return [];
    }
    try {
      final List<dynamic> decoded = jsonDecode(jsonString);
      // Import will be handled in ai_providers.dart to avoid circular dependency
      return decoded;
    } catch (e) {
      return [];
    }
  }

  // Remember only the disclosure scope on this device, never the report.
  String? get readingAnalysisApprovedScope =>
      prefs.getString(_analysisReminderKey);

  Future<void> setReadingAnalysisApprovedScope(String? scope) async {
    if (scope == null) {
      await prefs.remove(_analysisReminderKey);
    } else {
      await prefs.setString(_analysisReminderKey, scope);
    }
    notifyListeners();
  }

  Future<bool> saveAiPrompt(AiPrompts identifier, String prompt) =>
      _storeText('aiPrompt_${identifier.name}', prompt);

  String getAiPrompt(AiPrompts identifier) {
    String? aiPrompt = prefs.getString('aiPrompt_${identifier.name}');
    if (aiPrompt == null) {
      return identifier.getPrompt();
    }
    return aiPrompt;
  }

  Future<bool> deleteAiPrompt(AiPrompts identifier) =>
      _storeText('aiPrompt_${identifier.name}', null);

  // Device-only consent. Never store the URL, key or chat content here.
  String _approvalScope(AiProvider p) {
    final scope = jsonEncode([p.protocol.code, p.url.trim(), p.model.trim()]);
    return '${p.id}:${sha256.convert(utf8.encode(scope))}';
  }

  Map<String, List<String>> get _toolApprovals {
    final raw = prefs.get(_toolApprovalsKey);
    if (raw is! String) return {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        return {
          for (final entry in decoded.entries)
            if (entry.value is List)
              entry.key: AiToolRegistry.sanitizeIds(
                (entry.value as List).whereType<String>().toList(),
              ),
        };
      }
    } on FormatException {
      // A malformed preference grants nothing.
    }
    return {};
  }

  bool get hasToolApprovals => _toolApprovals.isNotEmpty;

  List<String> approvedChatTools(AiProvider provider) {
    if (!provider.canSend) return const [];
    final ids = _toolApprovals[_approvalScope(provider)];
    if (ids == null) return const [];
    return ids.where(availableAiToolIds.contains).toList();
  }

  Future<bool> saveChatTools(AiProvider provider, List<String> ids) {
    final approvals = _toolApprovals;
    final scope = _approvalScope(provider);
    if (ids.isEmpty) {
      approvals.remove(scope);
    } else {
      if (!provider.canSend || !ids.every(availableAiToolIds.contains)) {
        return Future.value(false);
      }
      approvals[scope] = AiToolRegistry.sanitizeIds(ids);
    }
    return _saveApprovals(approvals);
  }

  Future<bool> clearChatTools({String? providerId}) {
    final approvals = _toolApprovals;
    approvals.removeWhere(
      (key, _) => providerId == null || key.startsWith('$providerId:'),
    );
    return _saveApprovals(approvals);
  }

  Future<bool> _saveApprovals(Map<String, List<String>> approvals) {
    approvals.removeWhere((_, ids) => ids.isEmpty);
    return _storeText(
      _toolApprovalsKey,
      approvals.isEmpty ? null : jsonEncode(approvals),
    );
  }

  List<String> get availableAiToolIds =>
      enabledAiToolIds.where(aiPrivacy.allowsTool).toList();

  List<String> get enabledAiToolIds {
    final stored = prefs.getStringList(_enabledAiToolsKey);
    if (stored == null) {
      return AiToolRegistry.defaultEnabledToolIds();
    }
    if (stored.isEmpty) {
      return const [];
    }
    final sanitized = AiToolRegistry.sanitizeIds(stored);
    if (sanitized.isEmpty && stored.isNotEmpty) {
      return AiToolRegistry.defaultEnabledToolIds();
    }
    return sanitized;
  }

  set enabledAiToolIds(List<String> ids) {
    final enabled = AiToolRegistry.sanitizeIds(ids);
    final approvals = _toolApprovals;
    if (approvals.isNotEmpty) {
      for (final tools in approvals.values) {
        tools.removeWhere((tool) => !enabled.contains(tool));
      }
      _saveApprovals(approvals);
    }
    prefs.setStringList(_enabledAiToolsKey, enabled);
    notifyListeners();
  }

  bool isAiToolEnabled(String id) {
    return availableAiToolIds.contains(id);
  }

  void resetEnabledAiTools() {
    prefs.remove(_enabledAiToolsKey);
    notifyListeners();
  }

  set autoSummaryPreviousContent(bool status) {
    prefs.setBool('autoSummaryPreviousContent', status);
    notifyListeners();
  }

  bool get autoSummaryPreviousContent {
    return prefs.getBool('autoSummaryPreviousContent') ?? false;
  }

  set autoSummaryDelayLevel(int level) {
    prefs.setInt('autoSummaryDelayLevel', level.clamp(0, 5));
    notifyListeners();
  }

  int get autoSummaryDelayLevel {
    return prefs.getInt('autoSummaryDelayLevel') ?? 0;
  }

  DateTime? getLastAutoSummaryTimestamp(int bookId) {
    final str = prefs.getString('lastAutoSummaryTimestamp_$bookId');
    if (str == null) return null;
    return DateTime.tryParse(str);
  }

  void setLastAutoSummaryTimestamp(int bookId, DateTime time) {
    prefs.setString('lastAutoSummaryTimestamp_$bookId', time.toIso8601String());
  }

  List<UserPrompt> get userPrompts {
    final jsonString = prefs.getString(_userPromptsKey);
    if (jsonString == null || jsonString.isEmpty) return [];

    try {
      final List<dynamic> jsonList = jsonDecode(jsonString);
      return jsonList
          .map((json) => UserPrompt.fromJson(json as Map<String, dynamic>))
          .toList();
    } catch (e) {
      AnxLog.severe('Error loading user prompts');
      return [];
    }
  }

  set userPrompts(List<UserPrompt> prompts) {
    final jsonList = prompts.map((p) => p.toJson()).toList();
    prefs.setString(_userPromptsKey, jsonEncode(jsonList));
    notifyListeners();
  }

  set maxAiCacheCount(int count) {
    prefs.setInt('maxAiCacheCount', count);
    notifyListeners();
  }

  int get maxAiCacheCount {
    return prefs.getInt('maxAiCacheCount') ?? 300;
  }

  set aiChatFontSize(double size) {
    prefs.setDouble('aiChatFontSize', size);
    notifyListeners();
  }

  double get aiChatFontSize {
    return prefs.getDouble('aiChatFontSize') ?? 14.0;
  }

  AiPanelPositionEnum get aiPanelPosition {
    return AiPanelPositionEnum.fromCode(
      prefs.getString('aiPanelPosition') ?? 'right',
    );
  }

  set aiPanelPosition(AiPanelPositionEnum position) {
    prefs.setString('aiPanelPosition', position.code);
    notifyListeners();
  }

  CodeHighlightThemeEnum get codeHighlightTheme {
    return CodeHighlightThemeEnum.fromCode(
      prefs.getString('codeHighlightTheme') ?? 'default',
    );
  }

  set codeHighlightTheme(CodeHighlightThemeEnum theme) {
    prefs.setString('codeHighlightTheme', theme.code);
    notifyListeners();
  }

  // AI chat display mode configuration
  AiChatDisplayMode get aiChatDisplayMode {
    return AiChatDisplayMode.fromCode(
      prefs.getString('aiChatDisplayMode') ?? 'adaptive',
    );
  }

  set aiChatDisplayMode(AiChatDisplayMode mode) {
    prefs.setString('aiChatDisplayMode', mode.code);
    notifyListeners();
  }

  // AI panel width (for split mode)
  double get aiPanelWidth {
    return prefs.getDouble('aiPanelWidth') ?? 300;
  }

  set aiPanelWidth(double width) {
    prefs.setDouble('aiPanelWidth', width);
    notifyListeners();
  }

  // AI panel height (for split mode)
  double get aiPanelHeight {
    return prefs.getDouble('aiPanelHeight') ?? 300;
  }

  set aiPanelHeight(double height) {
    prefs.setDouble('aiPanelHeight', height);
    notifyListeners();
  }
}
