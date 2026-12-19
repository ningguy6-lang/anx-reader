import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/models/ai_provider.dart';
import 'package:anx_reader/service/book_cover.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:langchain_core/chat_models.dart';

import 'model_gateway.dart';

/// Derive the image route from the saved account, never from its display name.
/// A temporary key is scoped to one of the two official image endpoints.
class CoverDestination {
  const CoverDestination._(this.endpoint, this.account);
  final Uri endpoint;
  final AiProvider? account;

  static final _openAI = Uri.parse(
    'https://api.openai.com/v1/images/generations',
  );
  static final _ark = Uri.parse(
    'https://ark.cn-beijing.volces.com/api/v3/images/generations',
  );
  static const _gpt = [
    'gpt-image-2.6-flare',
    'gpt-image-2.6-sunburst',
    'gpt-image-2.5-flare',
    'gpt-image-2.5-sunburst',
    'gpt-image-2',
  ];
  static const _doubao = [
    'doubao-seedream-5-5-261028',
    'doubao-seedream-5-0-flash-260915',
    'doubao-seedream-5-0-pro-260628',
    'doubao-seedream-4-0-260415',
  ];
  static bool _isImage(String model) =>
      model.startsWith('gpt-image-') || model.startsWith('doubao-seedream-');
  static final _validModel = RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9._:/-]{0,199}$');
  bool get _official => endpoint == _openAI || endpoint == _ark;
  bool get seedream => endpoint == _ark;
  String get title => account?.title ?? (seedream ? '豆包 · 火山方舟' : 'OpenAI');
  List<String> get models {
    final configured = account?.model.trim() ?? '';
    return <String>{
      if (_isImage(configured) ||
          (configured.isNotEmpty &&
              account!.url.endsWith('/images/generations')))
        configured,
      if (seedream) ..._doubao else ..._gpt,
    }.toList();
  }

  static Uri? _imageEndpoint(AiProvider p) {
    if (p.protocol != AiProtocol.openai || !p.enabled || !p.hasValidKey) {
      return null;
    }
    final url = Uri.tryParse(p.url.trim());
    if (url == null ||
        url.scheme != 'https' ||
        url.host.isEmpty ||
        url.userInfo.isNotEmpty ||
        url.hasQuery ||
        url.hasFragment) {
      return null;
    }
    var path = url.path.replaceFirst(RegExp(r'/+$'), '');
    path = path.replaceFirst(
      RegExp(r'/(chat/completions|responses|images/generations)$'),
      '',
    );
    if (path.isEmpty) path = url.host == _ark.host ? '/api/v3' : '/v1';
    final target = url.replace(path: '$path/images/generations');
    if (target == _openAI || target == _ark) return target;
    // Custom gateways must expose an explicit OpenAI-compatible endpoint.
    // Do not propose a built-in text-only provider as a cover generator.
    if (p.isBuiltin &&
        !_isImage(p.model) &&
        !url.path.endsWith('/images/generations')) {
      return null;
    }
    if (!RegExp(
      r'/(chat/completions|images/generations|responses|v1|api/v3)/?$',
    ).hasMatch(url.path)) {
      return null;
    }
    return target;
  }

  static List<CoverDestination> choices(
    List<AiProvider> providers,
    String selected,
  ) {
    final saved = <CoverDestination>[];
    for (final provider in providers) {
      if (ModelGateway.resolve(providers: providers, id: provider.id) !=
          provider) {
        continue;
      }
      final endpoint = _imageEndpoint(provider);
      if (endpoint != null) saved.add(CoverDestination._(endpoint, provider));
    }
    bool recommended(CoverDestination d) =>
        d._official ||
        _isImage(d.account!.model) ||
        d.account!.url.endsWith('/images/generations');
    final preferred = saved.where(recommended);
    return [
      ...preferred.where((d) => d.account!.id == selected),
      ...preferred.where((d) => d.account!.id != selected),
      for (final uri in [_openAI, _ark])
        if (!saved.any((d) => d.endpoint == uri)) CoverDestination._(uri, null),
      ...saved.where((d) => !recommended(d)),
    ];
  }

  /// Keep the original record untouched for credential rotation. Only the
  /// per-request snapshot has the image model and image endpoint.
  AiProvider recipient(String model, String temporaryKey) {
    final key = account?.currentApiKey ?? temporaryKey.trim();
    if (key.isEmpty ||
        key == 'YOUR_API_KEY' ||
        !RegExp(r'^[!-~]+$').hasMatch(key)) {
      throw const CoverError('请填写所选生图服务的有效 API Key。');
    }
    if (!_validModel.hasMatch(model)) {
      throw const CoverError('请检查生图模型或接入点 ID。');
    }
    if (account != null) {
      return account!.copyWith(url: endpoint.toString(), model: model);
    }
    return AiProvider(
      id: 'cover-${endpoint.host}',
      title: title,
      url: endpoint.toString(),
      protocol: AiProtocol.openai,
      model: model,
      apiKeys: [AiApiKey(id: 'temporary', key: key)],
    );
  }
}

String coverPrompt(String title, String author) {
  return '设计一张 2:3 竖版图书封面，画面铺满，正视平面设计，不要书本样机或边框。'
      '从书名提炼主题意象，构图简洁，文字清晰，四周留出安全边距。'
      '\n书名：$title${author.trim().isEmpty ? '' : '\n作者：$author'}';
}

/// One click, one paid generation. No chat history, tools, reference images,
/// redirects, URL fetches or automatic retries.
class CoverGeneration {
  CoverGeneration(
    this.destination, {
    this.transport,
    this.timeout = const Duration(minutes: 4),
  });
  final CoverDestination destination;
  final http.Client? transport;
  final Duration timeout;
  ReadingJob? _job;
  http.Client? _client;
  bool _closed = false;

  http.Client _connect() =>
      transport ??
      IOClient(
        HttpClient()
          ..badCertificateCallback = null
          ..connectionTimeout = const Duration(seconds: 15),
      );

  void close() {
    if (_closed) return;
    _closed = true;
    _job?.cancel();
    (_client ?? transport)?.close();
  }

  /// Explicit lookup only. Send no book information to the models endpoint.
  /// A visible model can still require separate generation permissions.
  Future<List<String>> availableModels({
    required String temporaryKey,
    required bool Function() active,
  }) async {
    if (_closed || _client != null) throw const CoverError('本次查询已结束。');
    final provider = ModelGateway.lock(
      destination.recipient(destination.models.first, temporaryKey),
    );
    final client = _client = _connect();
    final endpoint = destination.endpoint.resolve('../models');
    bool current() => !_closed && active();
    Future<List<String>> lookup() async {
      await ModelGateway.window.reserve(Prefs().aiRpm, current);
      if (!current() || endpoint.origin != destination.endpoint.origin) {
        throw const CoverError('服务设置已变更，请重新选择。');
      }
      final request = http.Request('GET', endpoint)
        ..followRedirects = false
        ..headers['Authorization'] = 'Bearer ${provider.currentApiKey}';
      final response = await client.send(request);
      if (response.statusCode == 401 || response.statusCode == 403) {
        throw const CoverError('请检查 API Key 和模型列表权限。');
      }
      if (response.statusCode != 200) throw const FormatException();
      final buffer = BytesBuilder(copy: false);
      await for (final chunk in response.stream) {
        if (!current() || buffer.length + chunk.length > 4 * 1024 * 1024) {
          throw const FormatException();
        }
        buffer.add(chunk);
      }
      final data = jsonDecode(utf8.decode(buffer.takeBytes()))['data'] as List;
      final ids = <String>{};
      for (final item in data.whereType<Map>()) {
        final id = item['id'];
        if (id is! String || !CoverDestination._validModel.hasMatch(id)) {
          continue;
        }
        final tasks = item['task_type'];
        if (tasks is List &&
            tasks.isNotEmpty &&
            !tasks.contains('TextToImage')) {
          continue;
        }
        if (CoverDestination._isImage(id) ||
            item['domain'] == 'ImageGeneration' ||
            tasks is List && tasks.contains('TextToImage')) {
          ids.add(id);
        }
      }
      if (ids.isEmpty) throw const CoverError('没有找到可识别的生图模型，可手动选择或填写 ID。');
      return <String>{
        ...destination.models.where(ids.contains),
        ...ids,
      }.toList();
    }

    try {
      return await lookup().timeout(const Duration(seconds: 25));
    } on CoverError {
      rethrow;
    } catch (_) {
      throw const CoverError('未获取到模型列表，可以手动选择生图模型。');
    } finally {
      close();
    }
  }

  Future<PreparedCover> generate({
    required String prompt,
    required String model,
    String temporaryKey = '',
    required bool Function() active,
  }) async {
    if (_closed || _client != null) throw const CoverError('本次生成已结束。');
    final text = prompt.trim();
    if (text.isEmpty || text.length > 4000) {
      throw const CoverError('请输入 1 至 4000 个字符的提示词。');
    }
    final recipient = destination.recipient(model.trim(), temporaryKey);
    final job = _job = ReadingJob(
      recipient,
      grants: const [ReadingGrant.input],
      active: active,
    );
    final client = ModelHttpClient(job, transport: _connect());
    _client = client;
    try {
      final seed =
          destination.seedream ||
          recipient.model.startsWith('doubao-seedream-');
      final request = http.Request('POST', destination.endpoint)
        ..headers.addAll({
          'Content-Type': 'application/json',
          'Authorization': 'Bearer ${job.provider.currentApiKey}',
        })
        ..bodyBytes = utf8.encode(
          jsonEncode({
            'model': job.provider.model,
            'prompt': text,
            'size': seed ? '1664x2496' : '1024x1536',
            if (seed) ...{
              'response_format': 'b64_json',
              'sequential_image_generation': 'disabled',
            } else ...{
              'n': 1,
              if (!recipient.model.startsWith('gpt-image-'))
                'response_format': 'b64_json',
            },
          }),
        );
      job.prepare([ChatMessage.humanText(text)], ReadingGrant.input);
      final body = await _send(client, request, job).timeout(timeout);
      job.require(ReadingGrant.input);
      final bytes = await compute(_decode, body);
      job.require(ReadingGrant.input);
      final cover = await PreparedCover.fromBytes(bytes);
      job.require(ReadingGrant.input);
      return cover;
    } on CoverError {
      rethrow;
    } on TimeoutException {
      throw const CoverError('等待生图超时。服务端可能仍在处理，请先查看用量再重试。');
    } catch (_) {
      if (!job.current) throw const CoverError('服务设置已变更或生成已停止。');
      throw const CoverError('未取得有效图片，请检查网络和生图服务。');
    } finally {
      close();
    }
  }

  Future<Uint8List> _send(
    ModelHttpClient client,
    http.Request request,
    ReadingJob job,
  ) async {
    final response = await client.send(request);
    if (response.statusCode != 200) {
      throw CoverError(switch (response.statusCode) {
        401 || 403 => '请检查 API Key 和该模型的生图权限。',
        400 || 404 || 422 => '请检查生图模型 ID、接入点和提示词。',
        429 => '已达服务限额，请检查余额或稍后再试。',
        _ => '生图失败（HTTP ${response.statusCode}），请检查服务配置。',
      });
    }
    const limit = 46 * 1024 * 1024;
    const large = CoverError('生图结果过大，请改用较小的图片。');
    if ((response.contentLength ?? 0) > limit) throw large;
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response.stream) {
      job.require(ReadingGrant.input);
      if (bytes.length + chunk.length > limit) throw large;
      bytes.add(chunk);
    }
    return bytes.takeBytes();
  }
}

Uint8List _decode(Uint8List bytes) {
  const invalid = CoverError('服务没有返回有效的 Base64 图片，请检查模型和图片接口。');
  try {
    final json = jsonDecode(utf8.decode(bytes));
    if (json is! Map) throw invalid;
    final data = json['data'];
    if (data is! List || data.isEmpty || data.first is! Map) throw invalid;
    final value = data.first['b64_json'];
    if (value is! String || value.isEmpty) throw invalid;
    return base64Decode(value);
  } catch (_) {
    throw invalid;
  }
}
