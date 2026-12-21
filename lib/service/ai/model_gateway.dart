import 'dart:async';
import 'dart:convert';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/enums/ai_reasoning_effort.dart';
import 'package:anx_reader/service/ai/model_reasoning.dart';
import 'package:anx_reader/models/ai_provider.dart';
import 'package:langchain_core/chat_models.dart';
import 'package:http/http.dart' as http;

import 'langchain_ai_config.dart';
import 'ai_endpoint.dart';
import 'ai_request_failure.dart';
import 'custom_ai_keys.dart';
import 'privacy.dart';

/// The timestamp is reserved synchronously. Every waiter must check the
/// sliding window again after waking, including simultaneous wakeups.
class CallWindow {
  CallWindow({DateTime Function()? now, Future<void> Function(Duration)? sleep})
    : _now = now ?? DateTime.now,
      _sleep = sleep ?? Future<void>.delayed;
  final DateTime Function() _now;
  final Future<void> Function(Duration) _sleep;
  final _times = <DateTime>[];

  Future<void> reserve(int rpm, bool Function() active) async {
    while (active()) {
      final now = _now();
      _times.removeWhere(
        (t) => now.difference(t) >= const Duration(minutes: 1),
      );
      if (rpm <= 0 || _times.length < rpm) {
        _times.add(now);
        return;
      }
      final delay = _times[_times.length - rpm]
          .add(const Duration(minutes: 1))
          .difference(now);
      await _sleep(
        delay > const Duration(seconds: 1) ? const Duration(seconds: 1) : delay,
      );
    }
    throw StateError('请求已取消');
  }
}

enum ReadingGrant {
  input(null, null),
  promptTemplate(AiData.promptTemplate, AiExtra.promptRequirements),
  statistics(AiData.readingInfo, AiExtra.activity),
  bookInfo(AiData.readingInfo, null),
  selection(AiData.bookText, null),
  visible(AiData.bookText, AiExtra.context),
  ahead(AiData.bookText, AiExtra.context),
  context(AiData.bookText, AiExtra.context),
  examples(AiData.bookText, AiExtra.context),
  chapter(AiData.bookText, AiExtra.chapters),
  book(AiData.bookText, AiExtra.chapters),
  narration(AiData.bookText, AiExtra.narration),
  notes(AiData.notes, AiExtra.counts),
  localReportNotes(null, null),
  web(null, null),
  tools(null, null),
  voice(null, null);

  const ReadingGrant(this.data, this.extra);
  final AiExtra? extra;
  final AiData? data;
}

class ModelGateway {
  static final window = CallWindow();

  static Iterable<AiProvider> storedProviders() => Prefs().getAiProviders().map(
    (raw) => CustomAiKeys.device.attach(
      AiProvider.fromJson(raw as Map<String, dynamic>),
    ),
  );

  static AiProvider? resolve({Iterable<AiProvider>? providers, String? id}) {
    final selected = id ?? Prefs().selectedAiService;
    final all = providers ?? storedProviders();
    final matches = all.where((p) => p.id == selected).take(2).toList();
    return matches.length == 1 && matches.single.enabled
        ? matches.single
        : null;
  }

  static AiProvider lock(AiProvider? provider) {
    if (provider == null || !provider.canSend) {
      throw StateError('请先配置 AI 服务、模型和密钥');
    }
    return provider.copyWith(apiKeys: List.unmodifiable(provider.apiKeys));
  }

  static LangchainAiConfig config(AiProvider recipient) {
    final p = lock(recipient);
    return LangchainAiConfig.fromProvider(
      providerId: p.id,
      protocol: p.protocol,
      model: p.model,
      apiKey: p.currentApiKey!,
      url: p.url,
      reasoningEffort: p.effort,
    );
  }

  static List<AiProvider> rotate(List<AiProvider> providers, AiProvider sent) {
    final current = resolve(providers: providers, id: sent.id);
    if (current != sent || sent.usableKeys.length < 2) return providers;
    return [
      for (final p in providers)
        if (p.id == sent.id)
          p.copyWith(keyIndex: p.keyIndex + 1, updatedAt: DateTime.now())
        else
          p,
    ];
  }
}

/// Pinned request scope. The actual model call, including every tool follow-up,
/// consumes its own slot. A cancelled generation can neither send nor publish.
class ReadingJob {
  ReadingJob(
    AiProvider recipient, {
    required Iterable<ReadingGrant> grants,
    required this.active,
    this.bookKey,
    this.statisticsPrivacy,
    this.maxCalls = 1,
    this.maxCharacters = 256000,
    int? rpm,
    CallWindow? limiter,
    Iterable<String> tools = const [],
  }) : provider = ModelGateway.lock(recipient),
       generation = ++_sequence,
       grants = Set.unmodifiable(grants),
       tools = List.unmodifiable(tools),
       rpm = rpm ?? Prefs().aiRpm,
       limiter = limiter ?? ModelGateway.window;
  static int _sequence = 0;
  final AiProvider provider;
  final int generation, maxCalls, maxCharacters, rpm;
  final Set<ReadingGrant> grants;
  final List<String> tools;
  final AiPrivacy privacy = Prefs().aiPrivacy;
  final String? bookKey;
  // Only a pre-filtered statistics snapshot may cover multiple books.
  final AiPrivacy? statisticsPrivacy;
  // All grants contribute, even when the actual call uses a transport grant
  // such as web/voice or carries results from a previous tool round.
  late final Set<AiData> _data = {
    for (final grant in grants)
      if (grant.data case final data?) data,
    for (final id in tools) ...privacy.toolScope(id),
  };
  late final AiData? _blocked = _checkSource();
  AiData? _checkSource() {
    for (final grant in grants) {
      final data = grant.data;
      if (data == null) continue;
      if (!privacy.available(data, grant.extra)) return data;
      if (grant == ReadingGrant.statistics || grant == ReadingGrant.notes) {
        final snapshot = statisticsPrivacy;
        if (snapshot != null) {
          if (!privacy.stillAllows(data, snapshot)) return data;
        } else if (privacy.rule(data).filtered) {
          return data;
        }
      } else if (!privacy.rule(data).accepts(bookKey)) {
        return data;
      }
    }
    for (final id in tools) {
      if (privacy.blockedTool(id) case final data?) return data;
    }
    return null;
  }

  AiData? get _denied {
    if (_blocked != null) return _blocked;
    final now = Prefs().aiPrivacy;
    for (final data in _data) {
      if (!now.stillAllows(data, privacy)) return data;
    }
    return null;
  }

  void checkPrivacy() {
    if (_denied case final data?) throw AiPrivacyDenied(data);
  }

  final CallWindow limiter;
  final bool Function() active;
  int _used = 0, _characters = 0;
  bool _closed = false;
  int get calls => _used;
  bool get current => !_closed && active() && _denied == null;
  void cancel() => _closed = true;
  void require(ReadingGrant grant) {
    checkPrivacy();
    if (_closed || !active() || !grants.contains(grant)) {
      throw StateError('请求已取消或超出授权范围');
    }
  }

  bool _pending = false;
  void prepare(List<ChatMessage> messages, ReadingGrant grant) {
    if (grant == ReadingGrant.localReportNotes) {
      throw StateError('本地报告附注不能用于模型请求');
    }
    // A transport is not permission to send arbitrary content.
    if (grant == ReadingGrant.web &&
        !grants.any(
          (g) =>
              g == ReadingGrant.input ||
              g == ReadingGrant.voice ||
              g.data != null,
        )) {
      throw StateError('联网请求缺少数据来源');
    }
    if (grant == ReadingGrant.tools && tools.isEmpty) {
      throw StateError('工具请求缺少授权工具');
    }
    if (_pending) throw StateError('还有未发送的请求');
    require(grant);
    final size = messages.fold<int>(
      0,
      (n, m) => n + jsonEncode(m.toMap()).length,
    );
    if (_used >= maxCalls || size + _characters > maxCharacters) {
      throw StateError('已达本次请求预算');
    }
    ++_used;
    _characters += size;
    _pending = true;
  }

  // Direct adapters (hosted search and injected offline models) have no SDK
  // transport callback. They consume the same one-shot permit here.
  Future<void> before(List<ChatMessage> messages, ReadingGrant grant) async {
    prepare(messages, grant);
    await _dispatch();
  }

  Future<void> _dispatch() async {
    checkPrivacy();
    if (!_pending || !current) throw StateError('未授权的模型调用');
    _pending = false;
    await limiter.reserve(rpm, () {
      checkPrivacy();
      return current;
    });
    checkPrivacy();
    if (!current) throw StateError('请求已取消');
  }
}

/// SDK retries and redirects cannot spend a second request on one approved
/// round. Take the shared RPM slot at the HTTP boundary, including tools.
class ModelHttpClient extends http.BaseClient {
  ModelHttpClient(this.job, {http.Client? transport})
    : _inner = transport ?? http.Client(),
      _endpoint = null;
  ModelHttpClient.chat(this.job)
    : _inner = http.Client(),
      _endpoint = AiEndpoint.parse(
        job.provider.url,
        job.provider.protocol,
        exact: isCustomAiProfile(job.provider.id),
      ).request;
  final Uri? _endpoint;
  final ReadingJob job;
  final http.Client _inner;
  bool _closed = false;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (_closed ||
        request.url.origin != Uri.parse(job.provider.url.trim()).origin ||
        request.method != 'POST') {
      throw StateError('模型接收方不一致');
    }
    request.followRedirects = false;
    if (job.provider.effort != AiReasoningEffort.auto) {
      if (request is! http.Request) throw StateError('无法为此请求设置思考强度');
      final body =
          jsonDecode(utf8.decode(request.bodyBytes)) as Map<String, dynamic>;
      job.provider.applyReasoning(body);
      request.bodyBytes = utf8.encode(jsonEncode(body));
    }
    await job._dispatch();
    job.checkPrivacy();
    if (_closed || !job.current) throw StateError('请求已取消');
    // SDKs append fixed paths. Pin custom proxies to the exact URL shown
    // to the user without following redirects or forwarding to another host.
    final endpoint = _endpoint;
    if (endpoint != null && request.url != endpoint) {
      if (endpoint.origin != request.url.origin || request is! http.Request) {
        throw StateError('模型接收方不一致');
      }
      final pinned = http.Request(request.method, endpoint)
        ..followRedirects = false
        ..headers.addAll(request.headers)
        ..bodyBytes = request.bodyBytes;
      request = pinned;
    }
    final response = await _inner.send(request);
    if ((endpoint != null || job.provider.protocol == AiProtocol.gemini) &&
        (response.statusCode < 200 || response.statusCode >= 300)) {
      throw await AiRequestFailure.fromResponse(
        response,
        providerId: job.provider.id,
      );
    }
    return response;
  }

  @override
  void close() {
    if (_closed) return;
    _closed = true;
    _inner.close();
  }
}
