import 'dart:convert';

import 'package:anx_reader/service/vault/device_store.dart';

enum ConversionService {
  marker('Marker 自建服务'),
  datalab('Datalab 云端'),
  epub('通用 EPUB 接口');

  const ConversionService(this.label);
  final String label;
}

class ConversionFailure implements Exception {
  const ConversionFailure(this.message);
  final String message;
}

typedef ConversionOverview = ({
  ConversionService service,
  Uri endpoint,
  bool hasKey,
  bool ask,
});

class ConversionConfig {
  static const device = SystemDeviceStore.conversion();
  static const cloudUrl = 'https://www.datalab.to/api/v1/convert';
  static const localUrl = 'http://127.0.0.1:8000/marker/upload';

  final ConversionService service;
  final Uri endpoint;
  final String key;
  final bool ask;
  static final _overviews = Expando<ConversionOverview>();

  ConversionOverview get overview =>
      (service: service, endpoint: endpoint, hasKey: key.isNotEmpty, ask: ask);

  static Future<({bool needsAccess, ConversionOverview? saved})> settings(
    DeviceStore store, {
    bool edit = false,
  }) async {
    if (!edit) {
      final presence = await SystemDeviceStore.settingsPresence(store);
      if (presence == true) {
        final saved = _overviews[store];
        return (needsAccess: saved == null, saved: saved);
      }
      if (presence == false) return (needsAccess: false, saved: null);
    }
    return (needsAccess: false, saved: (await load(store))?.overview);
  }

  const ConversionConfig._(this.service, this.endpoint, this.key, this.ask);

  factory ConversionConfig({
    required ConversionService service,
    required String address,
    String apiKey = '',
    ConversionConfig? previous,
    bool restoreWarning = false,
  }) {
    final key = apiKey.trim();
    if (service == ConversionService.datalab && key.isEmpty) {
      throw const ConversionFailure('请填写 Datalab API Key。');
    }
    if (key.isNotEmpty && !RegExp(r'^[!-~]+$').hasMatch(key)) {
      throw const ConversionFailure('请检查 API Key 中的空格或特殊字符。');
    }
    final input = service == ConversionService.datalab
        ? cloudUrl
        : address.trim();
    var url = Uri.tryParse(input);
    if (url == null ||
        url.host.isEmpty ||
        url.userInfo.isNotEmpty ||
        url.hasQuery ||
        url.hasFragment ||
        input.contains('\\') ||
        url.port > 65535 ||
        url.port < 1) {
      throw const ConversionFailure('请填写完整接口地址，地址中不能包含账号、密码或查询参数。');
    }
    if (url.scheme != 'https' &&
        !(url.scheme == 'http' &&
            const {'localhost', '127.0.0.1', '::1'}.contains(url.host))) {
      throw const ConversionFailure('远程服务请使用 HTTPS，本机服务可使用 http://127.0.0.1。');
    }
    if (service == ConversionService.marker &&
        (url.path == '/' || url.path.isEmpty)) {
      url = url.replace(path: '/marker/upload');
    }
    final changed =
        previous == null ||
        previous.service != service ||
        previous.endpoint != url ||
        previous.key != key;
    return ConversionConfig._(
      service,
      url,
      key,
      restoreWarning || changed || previous.ask,
    );
  }

  ConversionConfig withWarning(bool enabled) =>
      ConversionConfig._(service, endpoint, key, enabled);

  Future<void> save([DeviceStore store = device]) async {
    await store.write(
      jsonEncode({
        'service': service.name,
        'url': endpoint.toString(),
        'key': key,
        'ask': ask,
      }),
    );
    _overviews[store] = overview;
  }

  static Future<void> clear(DeviceStore store) async {
    await store.delete();
    _overviews[store] = null;
  }

  static Future<ConversionConfig?> load([DeviceStore store = device]) async {
    final value = await store.read();
    if (value == null) {
      _overviews[store] = null;
      return null;
    }
    final json = jsonDecode(value) as Map<String, dynamic>;
    final config = ConversionConfig(
      service: ConversionService.values.byName(json['service'] as String),
      address: json['url'] as String,
      apiKey: json['key'] as String,
    );
    final saved = config.withWarning(
      json['ask'] != false || json['url'] != config.endpoint.toString(),
    );
    _overviews[store] = saved.overview;
    return saved;
  }
}
