import 'package:anx_reader/models/ai_provider.dart';

/// A user can enter the API base, a standard endpoint, or a gateway's
/// exact POST URL. A saved custom profile always contains the resolved URL.
class AiEndpoint {
  const AiEndpoint._(this.request, this.models, this.sdkBase);

  final Uri request;
  final Uri models;
  final String sdkBase;

  /// Change only a recognized route on explicit user selection. A proxy's
  /// arbitrary full URL (including its query) is otherwise opaque.
  static String changeProtocol(String input, AiProtocol from, AiProtocol to) {
    if (from == to || from.suffix.isEmpty || to.suffix.isEmpty) return input;
    final uri = Uri.tryParse(input.trim());
    if (uri == null || uri.host.isEmpty) return input;
    final path = uri.path.replaceFirst(RegExp(r'/+$'), '');
    if (!path.endsWith(from.suffix)) return input;
    final prefix = path.substring(0, path.length - from.suffix.length);
    return uri.replace(path: '$prefix${to.suffix}').toString();
  }

  static AiEndpoint parse(
    String input,
    AiProtocol protocol, {
    bool exact = false,
  }) {
    final value = input.trim();
    final uri = Uri.tryParse(value);
    if (uri == null ||
        !{'http', 'https'}.contains(uri.scheme) ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasFragment ||
        value.contains('\\') ||
        RegExp(r'\s').hasMatch(value) ||
        (uri.hasPort && (uri.port < 1 || uri.port > 65535))) {
      throw const FormatException('请填写有效的 HTTPS 或 HTTP 服务地址，不要包含用户名、密码或片段。');
    }
    if (uri.queryParameters.keys.any(
      (k) => RegExp(
        r'^(?:api[_-]?key|key|token|access_token|authorization|secret|password|signature|sig)$',
        caseSensitive: false,
      ).hasMatch(k),
    )) {
      throw const FormatException('请将密钥单独填入 API Key，不要放进地址。');
    }
    if (protocol == AiProtocol.gemini) {
      throw const FormatException('请选择 Completions、Responses 或 Messages 接口。');
    }
    final claude = protocol == AiProtocol.claude;
    final suffix = protocol.suffix;
    var path = uri.path.replaceFirst(RegExp(r'/+$'), '');
    if (!exact &&
        AiProtocol.chatFormats.any(
          (other) => other != protocol && path.endsWith(other.suffix),
        )) {
      throw FormatException('地址与 ${protocol.label} 不一致，请核对接口类型或使用基础地址。');
    }

    final Uri request;
    if (exact) {
      request = uri;
    } else {
      if (!path.endsWith(suffix)) {
        if (path.isEmpty || (claude && !path.endsWith('/v1'))) {
          path += '/v1';
        }
        path += suffix;
      }
      request = uri.replace(path: path);
    }
    final basePath = path.endsWith(suffix)
        ? path.substring(0, path.length - suffix.length)
        : path.substring(0, path.lastIndexOf('/').clamp(0, path.length));
    final models = uri.replace(path: '$basePath/models');
    // Anthropic appends /v1/messages. Keep any preceding proxy path.
    final sdkPath = claude
        ? basePath.replaceFirst(RegExp(r'/v1$'), '')
        : basePath;
    // Any query belongs to the final URL, never the SDK's path prefix.
    return AiEndpoint._(request, models, '${uri.origin}$sdkPath');
  }
}
