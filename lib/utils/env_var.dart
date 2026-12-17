import 'dart:io';

class EnvVar {
  static const bool isAppStore =
      String.fromEnvironment('isAppStore', defaultValue: 'false') == 'true';

  static const bool isPlayStore =
      String.fromEnvironment('isPlayStore', defaultValue: 'false') == 'true';
  static const bool isFdroid =
      String.fromEnvironment('isFdroid', defaultValue: 'false') == 'true';
  static const bool isOhosStore =
      String.fromEnvironment('isOhosStore', defaultValue: 'false') == 'true';

  static bool get _isChineseMainlandLocale =>
      Platform.localeName == 'zh_Hans_CN';

  static bool get isStoreBuild => isAppStore || isPlayStore;

  static bool get showIapPlaceHolder => isOhosStore;

  // No default server. A build must explicitly supply each HTTPS endpoint.
  static const updateUrl = String.fromEnvironment('ANX_UPDATE_URL');
  static const fontBaseUrl = String.fromEnvironment('ANX_FONT_BASE_URL');

  static bool _isHttpsUrl(String value) {
    if (value.isEmpty) return false;
    final uri = Uri.tryParse(value);
    return uri != null &&
        uri.isScheme('https') &&
        uri.host.isNotEmpty &&
        uri.userInfo.isEmpty;
  }

  static bool get enableCheckUpdate =>
      !isStoreBuild && !isFdroid && !isOhosStore && _isHttpsUrl(updateUrl);
  static bool get enableOnlineFonts => _isHttpsUrl(fontBaseUrl);
  static bool get enableInAppPurchase => isStoreBuild;

  static bool get enableOpenAiConfig =>
      !(isAppStore && _isChineseMainlandLocale) && !isOhosStore;

  static bool get enableAIFeature => !isOhosStore;
}
