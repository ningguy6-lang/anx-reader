import 'package:anx_reader/models/ai_provider.dart';

/// Helper class for API key rotation logic
class AiKeyRotator {
  /// Get the next available API key from the provider using round-robin strategy
  /// Returns null if no enabled keys are available
  static String? getNextKey(AiProvider provider) {
    return provider.currentApiKey;
  }

  /// Check if the provider has any valid (enabled and non-empty) API keys
  static bool hasValidKey(AiProvider provider) {
    return provider.hasValidKey;
  }

  /// Get all enabled keys for this provider
  static List<String> getEnabledKeys(AiProvider provider) {
    return provider.usableKeys
        .map((k) => k.key)
        .toList();
  }
}
