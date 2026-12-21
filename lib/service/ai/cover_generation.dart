import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:anx_reader/enums/ai_reasoning_effort.dart';
import 'package:anx_reader/models/ai_provider.dart';
import 'package:anx_reader/service/book_cover.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:langchain_core/chat_models.dart';

import 'ai_services.dart';
import 'cover_options.dart';
import 'model_gateway.dart';
import 'privacy.dart';

/// Resolve only the wire format and destination. The user selects the model
/// and the provider decides whether that model supports image generation.
class CoverDestination {
  CoverDestination(this.account) : endpoint = _endpoint(account);

  final AiProvider account;
  final Uri endpoint;
  bool get seedream => endpoint.host == 'ark.cn-beijing.volces.com';
  bool get zhipu => account.id == zhipuPreset.id;
  static String defaultSizeFor(Uri? uri) =>
      uri?.host == 'ark.cn-beijing.volces.com' ? '1664x2496' : '1024x1536';

  static Uri _endpoint(AiProvider account) {
    if (!account.protocol.usesBearer) {
      throw const CoverError('当前生图接口使用 OpenAI 兼容协议，无法通过所选协议发送。');
    }
    final url = Uri.tryParse(account.url.trim());
    if (url == null ||
        url.scheme != 'https' ||
        url.host.isEmpty ||
        url.userInfo.isNotEmpty ||
        url.hasQuery ||
        url.hasFragment) {
      throw const CoverError('生图需要有效的 HTTPS 服务地址，请在供应商设置中检查。');
    }
    final path = url.path.replaceFirst(RegExp(r'/+$'), '');
    if (path.endsWith('/images/generations')) return url;
    final base = path.isEmpty
        ? (url.host == 'ark.cn-beijing.volces.com' ? '/api/v3' : '/v1')
        : path.replaceFirst(RegExp(r'/(chat/completions|responses)$'), '');
    if (base == path && !RegExp(r'/v[0-9]+$').hasMatch(path)) {
      throw const CoverError('无法从当前地址确定生图接口，请检查供应商的 API 地址。');
    }
    return url.replace(path: '$base/images/generations');
  }

  AiProvider recipient(String model) {
    final key = account.currentApiKey;
    if (!account.enabled || key == null || !RegExp(r'^[!-~]+$').hasMatch(key)) {
      throw const CoverError('请在供应商设置中检查 API 密钥。');
    }
    if (model.trim().isEmpty) throw const CoverError('请选择模型。');
    return account.copyWith(
      url: endpoint.toString(),
      model: model.trim(),
      reasoningEffort: AiReasoningEffort.auto,
      modelEfforts: const {},
    );
  }
}

String coverPrompt(String title, String author) {
  return '设计一张图书封面，画面铺满，正视平面设计，不要书本样机或边框。'
      '从书名提炼主题意象，构图简洁，四周留出安全边距。'
      '\n书名：$title${author.trim().isEmpty ? '' : '\n作者：$author'}';
}

/// One click, one paid generation. No chat history, tools, reference images,
/// redirects or automatic retries. Only the explicit Zhipu preset receives
/// a signed image link instead of Base64 data.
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

  Future<PreparedCover> generate({
    required String prompt,
    bool includesBookInfo = true,
    String? bookKey,
    required String model,
    required bool Function() active,
    CoverOptions options = const CoverOptions(),
    ValueChanged<PreparedCover>? onPartialImage,
  }) async {
    if (_closed || _client != null) throw const CoverError('本次生成已结束。');
    final fields = options.fields(
      CoverDestination.defaultSizeFor(destination.endpoint),
    );
    final text = options.compose(prompt);
    if (text.isEmpty || text.length > 4000) {
      throw const CoverError('请输入 1 至 4000 个字符的提示词。');
    }
    final recipient = destination.recipient(model.trim());
    final job = _job = ReadingJob(
      recipient,
      bookKey: bookKey,
      grants: {
        ReadingGrant.input,
        if (includesBookInfo) ReadingGrant.bookInfo,
      },
      active: active,
    );
    final transport = _connect();
    final client = ModelHttpClient(job, transport: transport);
    _client = client;
    try {
      final request = http.Request('POST', destination.endpoint)
        ..headers.addAll({
          'Content-Type': 'application/json',
          if (options.streaming)
            'Accept': 'text/event-stream, application/json',
          'Authorization': 'Bearer ${job.provider.currentApiKey}',
        })
        ..bodyBytes = utf8.encode(
          jsonEncode({
            'model': job.provider.model,
            'prompt': text,
            ...fields,
            if (destination.seedream) ...{
              'response_format': 'b64_json',
              'sequential_image_generation': 'disabled',
            } else if (!destination.zhipu) ...{
              'n': 1,
              if (!options.advanced &&
                  destination.endpoint.host != 'api.openai.com')
                'response_format': 'b64_json',
            },
          }),
        );
      job.prepare([ChatMessage.humanText(text)], ReadingGrant.input);
      final bytes = await _send(
        client,
        transport,
        request,
        job,
        text,
        options.partialImages,
        onPartialImage,
      ).timeout(timeout);
      job.require(ReadingGrant.input);
      final cover = await PreparedCover.fromBytes(bytes);
      job.require(ReadingGrant.input);
      return cover;
    } on AiPrivacyDenied {
      rethrow;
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
    http.Client transport,
    http.Request request,
    ReadingJob job,
    String prompt,
    int previews,
    ValueChanged<PreparedCover>? onPartialImage,
  ) async {
    final response = await client.send(request);
    final status = response.statusCode;
    final failed = status < 200 || status >= 300;
    if (!failed &&
        previews > 0 &&
        response.headers['content-type']?.toLowerCase().startsWith(
              'text/event-stream',
            ) ==
            true) {
      return _streamImages(response, job, prompt, previews, onPartialImage);
    }
    final body = await _read(
      response,
      job,
      failed || destination.zhipu ? 64 * 1024 : 46 * 1024 * 1024,
    );
    // Only surface a short structured provider error, never a full response,
    // headers, a proxy's HTML page, the user's key or an echoed prompt.
    if (failed || body.length <= 64 * 1024) {
      final message = _providerError(body, job.provider.currentApiKey!, prompt);
      if (message != null) {
        throw CoverError(failed ? 'HTTP $status · $message' : message);
      }
    }
    if (failed) {
      throw CoverError(
        'HTTP $status · ${switch (status) {
          401 || 403 => '请检查 API 密钥和该模型的生图权限。',
          400 || 404 || 422 => '服务拒绝了生图请求，请检查模型和接口地址。',
          429 => '已达服务限额，请检查余额或稍后再试。',
          _ => '生图失败，请检查服务配置。',
        }}',
      );
    }
    if (destination.zhipu) {
      return _downloadZhipu(
        transport,
        body,
        job,
      ).timeout(const Duration(seconds: 45));
    }
    return compute(_decode, body);
  }

  // Bound each event before decoding it, and release partial frames as we go.
  // Closing an SSE stream (including [DONE]) never promotes a preview.
  Future<Uint8List> _streamImages(
    http.StreamedResponse response,
    ReadingJob job,
    String prompt,
    int previews,
    ValueChanged<PreparedCover>? onPartialImage,
  ) async {
    const limit = 46 * 1024 * 1024;
    var transferred = 0;
    var pendingLineBytes = 0;
    final chunks = response.stream.map<List<int>>((chunk) {
      job.require(ReadingGrant.input);
      transferred += chunk.length;
      if (transferred > limit * (previews + 1)) {
        throw const CoverError('预览数据过大，请减少预览次数或降低尺寸。');
      }
      // Bound a single unterminated line before LineSplitter buffers it.
      var start = 0;
      while (start < chunk.length) {
        final end = chunk.indexOf(10, start);
        pendingLineBytes += (end < 0 ? chunk.length : end) - start;
        if (pendingLineBytes > limit) throw const CoverError('生图结果过大。');
        if (end < 0) break;
        start = end + 1;
        pendingLineBytes = 0;
      }
      return chunk;
    });
    var name = '';
    final data = StringBuffer();
    var shown = 0;
    final lines = chunks
        .transform(utf8.decoder)
        .transform(const LineSplitter());
    await for (final line in lines) {
      job.require(ReadingGrant.input);
      if (line.startsWith('event:')) name = line.substring(6).trim();
      if (line.startsWith('data:')) {
        if (data.isNotEmpty) data.writeln();
        data.write(line.substring(5).trimLeft());
        if (data.length > limit) throw const CoverError('生图结果过大。');
      }
      if (line.isNotEmpty) continue;
      final event = name;
      name = '';
      if (data.isEmpty) continue;
      final payload = data.toString();
      data.clear();
      if (payload.trim() == '[DONE]') break;
      final frame = await compute(_parseFrame, (event, payload));
      job.require(ReadingGrant.input);
      if (frame == null) continue;
      if (frame.error) {
        final message = payload.length <= 65536
            ? _providerError(
                utf8.encode(payload),
                job.provider.currentApiKey!,
                prompt,
              )
            : null;
        throw CoverError(message ?? '生图服务返回了错误，请检查生成参数。');
      }
      if (!frame.partial) return frame.bytes;
      if (onPartialImage == null || shown >= previews) continue;
      try {
        final preview = await PreparedCover.fromBytes(frame.bytes);
        job.require(ReadingGrant.input);
        shown++;
        onPartialImage(preview);
      } on CoverError {
        // An invalid intermediate image does not invalidate the final result.
      }
    }
    throw const CoverError('生成中断，未收到最终图片。请先查看用量再重试。');
  }

  static String? _providerError(Uint8List body, String key, String prompt) {
    try {
      final json = jsonDecode(utf8.decode(body));
      if (json is! Map || json['data'] is List && json['error'] == null) {
        return null;
      }
      final error = json['error'] ?? json;
      final raw = error is Map ? error['message'] ?? error['detail'] : error;
      if (raw is! String || raw.trim().isEmpty) return null;
      final code = error is Map ? error['code']?.toString() : null;
      final prefix =
          code != null && RegExp(r'^[A-Za-z0-9_.-]{1,64}$').hasMatch(code)
          ? '$code · '
          : '';
      final message = '$prefix$raw'
          .replaceAll(key, '***')
          .replaceAll(prompt, '…')
          .replaceAll(
            RegExp(r'Bearer\s+\S+', caseSensitive: false),
            'Bearer ***',
          )
          .replaceAll(RegExp(r'https?://\S+', caseSensitive: false), '…')
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
      return message.length <= 320 ? message : '${message.substring(0, 320)}…';
    } on FormatException {
      return null;
    }
  }

  // Zhipu returns a short-lived URL. Use a fresh, unauthenticated GET and
  // never allow redirects, arbitrary hosts or a second generation request.
  Future<Uint8List> _downloadZhipu(
    http.Client transport,
    Uint8List body,
    ReadingJob job,
  ) async {
    const invalid = CoverError('智谱返回的图片链接无效或不受支持。');
    final data = jsonDecode(utf8.decode(body))['data'];
    if (data is! List || data.length != 1 || data.first is! Map) throw invalid;
    final resource = data.first['url'];
    final url = resource is String ? Uri.tryParse(resource) : null;
    if (url == null ||
        url.scheme != 'https' ||
        url.port != 443 ||
        url.userInfo.isNotEmpty ||
        url.hasFragment ||
        !const [
          '.bigmodel.cn',
          '.chatglm.cn',
          '.zhipuai.cn',
        ].any(url.host.endsWith)) {
      throw invalid;
    }
    job.require(ReadingGrant.input);
    final response = await transport.send(
      http.Request('GET', url)..followRedirects = false,
    );
    if (response.statusCode != 200) {
      throw const CoverError('智谱图片下载失败，请检查网络或链接有效期。');
    }
    return _read(response, job, PreparedCover.maxBytes);
  }

  Future<Uint8List> _read(
    http.StreamedResponse response,
    ReadingJob job,
    int limit,
  ) async {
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

typedef _Frame = ({bool partial, bool error, Uint8List bytes});

_Frame? _parseFrame((String, String) input) {
  final (event, payload) = input;
  final json = jsonDecode(payload);
  if (json is! Map) return null;
  final kind = json['type'] ?? event;
  if (event == 'error' ||
      json['error'] != null ||
      kind == 'error' ||
      kind == 'image_generation.failed') {
    return (partial: false, error: true, bytes: Uint8List(0));
  }
  final partial = kind == 'image_generation.partial_image';
  if (!partial && kind != 'image_generation.completed') return null;
  final value = json['b64_json'];
  if (value is! String || value.isEmpty) return null;
  try {
    return (partial: partial, error: false, bytes: base64Decode(value));
  } on FormatException {
    if (partial) return null;
    throw const CoverError('服务没有返回有效的最终图片。');
  }
}
