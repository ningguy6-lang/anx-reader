import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/service/ai/model_gateway.dart';
import 'package:anx_reader/service/ai/custom_ai_keys.dart';
import 'package:anx_reader/models/ai_provider.dart';
import 'package:anx_reader/service/ai/ai_services.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:uuid/uuid.dart';

part 'ai_providers.g.dart';

typedef ImageModelSelection = ({AiProvider account, String model});

@Riverpod(keepAlive: true)
class AiProviders extends _$AiProviders {
  @override
  List<AiProvider> build() {
    final rawProviders = Prefs().getAiProviders();

    // If empty, initialize with built-in providers migrated from old config
    if (rawProviders.isEmpty) {
      return _initializeDefaultProviders();
    }

    // Convert from JSON
    try {
      return ModelGateway.storedProviders().toList();
    } catch (e) {
      // If parsing fails, reinitialize
      return _initializeDefaultProviders();
    }
  }

  /// Initialize default providers from old configuration
  List<AiProvider> _initializeDefaultProviders() {
    final defaultServices = buildDefaultAiServices();
    final now = DateTime.now();

    final providers = defaultServices.map((option) {
      // Try to migrate from old config
      final oldConfig = Prefs().getAiConfig(option.identifier);
      final url = oldConfig['url'] ?? option.defaultUrl;
      final model = oldConfig['model'] ?? option.defaultModel;
      final apiKey = oldConfig['api_key'] ?? option.defaultApiKey;

      // Determine protocol from identifier
      AiProtocol protocol;
      switch (option.identifier) {
        case 'claude':
          protocol = AiProtocol.claude;
          break;
        case 'gemini':
          protocol = AiProtocol.gemini;
          break;
        default:
          protocol = AiProtocol.openai;
      }

      return AiProvider(
        id: option.identifier,
        title: option.title,
        logoAsset: option.logo,
        url: url,
        protocol: protocol,
        enabled: true,
        isBuiltin: true,
        apiKeys: apiKey.isNotEmpty && apiKey != 'YOUR_API_KEY'
            ? [
                AiApiKey(
                  id: const Uuid().v4(),
                  key: apiKey,
                  enabled: true,
                  createdAt: now,
                ),
              ]
            : [],
        model: model,
        keyIndex: 0,
        createdAt: now,
        updatedAt: now,
      );
    }).toList();

    // Save to storage
    Prefs().saveAiProviders(providers);

    return providers;
  }

  /// Get the currently selected provider
  AiProvider? getSelectedProvider() {
    return ModelGateway.resolve(providers: state);
  }

  ImageModelSelection? getDefaultImageModel() {
    final value = Prefs().defaultImageModel;
    if (value == null) return null;
    final account = ModelGateway.resolve(
      providers: state,
      id: value.providerId,
    );
    return account == null ? null : (account: account, model: value.model);
  }

  Future<bool> setDefaultImageModel(ImageModelSelection? choice) async {
    if (choice != null &&
        (choice.model.trim().isEmpty ||
            ModelGateway.resolve(providers: state, id: choice.account.id) !=
                choice.account)) {
      return false;
    }
    final saved = await Prefs().saveDefaultImageModel(
      choice == null
          ? null
          : (providerId: choice.account.id, model: choice.model.trim()),
    );
    if (ref.mounted) ref.notifyListeners();
    return saved;
  }

  /// Get a provider by its id, returns null if not found
  AiProvider? getProviderById(String id) {
    try {
      return state.firstWhere((p) => p.id == id);
    } catch (_) {
      return null;
    }
  }

  /// Set the selected provider
  void setSelectedProvider(String providerId) {
    Prefs().selectedAiService = providerId;
    ref.notifyListeners();
  }

  /// Add a new custom provider
  String addProvider(AiProvider provider) {
    final now = DateTime.now();
    final newProvider = provider.copyWith(
      id: const Uuid().v4(),
      createdAt: now,
      updatedAt: now,
    );

    state = [...state, newProvider];
    Prefs().saveAiProviders(state);
    return newProvider.id;
  }

  /// Update an existing provider
  void updateProvider(AiProvider provider) {
    final now = DateTime.now();
    final updatedProvider = provider.copyWith(updatedAt: now);

    state = [
      for (final p in state)
        if (p.id == provider.id) updatedProvider else p,
    ];
    Prefs().saveAiProviders(state);
  }

  Future<void> saveCustom(AiProvider provider) async {
    final now = DateTime.now();
    final updated = provider.copyWith(
      updatedAt: now,
      createdAt: provider.createdAt ?? now,
    );
    await CustomAiKeys.device.save(updated);
    // Editing a gateway (including a format switch in chat) keeps its place.
    state = [
      if (!state.any((p) => p.id == updated.id)) updated,
      for (final p in state)
        p.id == updated.id ? updated : p,
    ];
    Prefs().saveAiProviders(state);
  }

  /// Delete a provider (only custom providers can be deleted)
  Future<void> deleteProvider(String providerId) async {
    final provider = state.firstWhere((p) => p.id == providerId);

    if (provider.isBuiltin) {
      throw Exception('Cannot delete built-in provider');
    }

    if (Prefs().defaultImageModel?.providerId == providerId &&
        !await setDefaultImageModel(null)) {
      throw StateError('无法清除默认生图模型');
    }
    if (Prefs().hasToolApprovals &&
        !await Prefs().clearChatTools(providerId: providerId)) {
      throw StateError('无法清除工具授权');
    }
    if (isCustomAiProfile(providerId)) {
      await CustomAiKeys.device.remove(providerId);
    }
    state = state.where((p) => p.id != providerId).toList();
    Prefs().saveAiProviders(state);

    // Require a new explicit destination before any subsequent request.
    if (Prefs().selectedAiService == providerId) {
      setSelectedProvider('');
    }
  }

  /// Toggle provider enabled state
  void toggleProvider(String providerId, bool enabled) {
    state = [
      for (final p in state)
        if (p.id == providerId) p.copyWith(enabled: enabled) else p,
    ];
    Prefs().saveAiProviders(state);
  }

  /// Advance the key index for round-robin (called after successful API call)
  void advanceKeyIndex(String providerId, {AiProvider? sent}) {
    final recipient =
        sent ?? ModelGateway.resolve(providers: state, id: providerId);
    if (recipient == null || recipient.id != providerId) return;
    final next = ModelGateway.rotate(state, recipient);
    if (identical(next, state)) return;
    state = next;
    Prefs().saveAiProviders(state);
  }

  /// Add API key to a provider
  void addApiKey(String providerId, String key, {String? label}) {
    final provider = state.firstWhere((p) => p.id == providerId);
    final newKey = AiApiKey(
      id: const Uuid().v4(),
      key: key,
      enabled: true,
      label: label,
      createdAt: DateTime.now(),
    );

    final updatedProvider = provider.copyWith(
      apiKeys: [...provider.apiKeys, newKey],
      updatedAt: DateTime.now(),
    );

    updateProvider(updatedProvider);
  }

  /// Update an API key
  void updateApiKey(
    String providerId,
    String keyId, {
    String? key,
    String? label,
    bool? enabled,
  }) {
    final provider = state.firstWhere((p) => p.id == providerId);

    final updatedKeys = provider.apiKeys.map((k) {
      if (k.id == keyId) {
        return AiApiKey(
          id: k.id,
          key: key ?? k.key,
          enabled: enabled ?? k.enabled,
          label: label ?? k.label,
          createdAt: k.createdAt,
        );
      }
      return k;
    }).toList();

    final updatedProvider = provider.copyWith(
      apiKeys: updatedKeys,
      updatedAt: DateTime.now(),
    );

    updateProvider(updatedProvider);
  }

  /// Delete an API key
  void deleteApiKey(String providerId, String keyId) {
    final provider = state.firstWhere((p) => p.id == providerId);

    final updatedProvider = provider.copyWith(
      apiKeys: provider.apiKeys.where((k) => k.id != keyId).toList(),
      updatedAt: DateTime.now(),
    );

    updateProvider(updatedProvider);
  }

  /// Refresh providers (reload from storage)
  void refresh() {
    state = ModelGateway.storedProviders().toList();
  }
}
