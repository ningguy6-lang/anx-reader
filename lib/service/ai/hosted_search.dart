import 'package:anx_reader/models/ai_provider.dart';
import 'package:anx_reader/service/ai/model_gateway.dart';
import 'package:anx_reader/utils/ai_reasoning_parser.dart';
import 'package:dio/dio.dart';
import 'package:langchain_core/chat_models.dart';

import 'web_answer.dart';

enum SearchMode { off, standard, deep }

/// Detect the actual API, not the editable display name or provider ID.
/// A compatible chat API alone does not imply a hosted search service.
enum SearchApi {
  deepSeek,
  openAI,
  claude,
  gemini,
  dashScope,
  ark,
  openRouter,
  requesty;

  static SearchApi? identify(String url, AiProtocol protocol) {
    final uri = Uri.tryParse(url.trim());
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.port != 443 ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment) {
      return null;
    }
    final path = uri.path.replaceFirst(RegExp(r'/$'), '');
    if (protocol == AiProtocol.gemini) {
      return uri.host == 'generativelanguage.googleapis.com' &&
              const {'', '/v1beta', '/v1'}.contains(path)
          ? gemini
          : null;
    }
    if (protocol == AiProtocol.claude) {
      return uri.host == 'api.anthropic.com' &&
              const {'', '/v1', '/v1/messages'}.contains(path)
          ? claude
          : null;
    }
    final base = path.replaceFirst(
      RegExp(r'/(chat/completions|responses)$'),
      '',
    );
    if (base == '/compatible-mode/v1' &&
        RegExp(r'^[a-z0-9-]+\.[a-z0-9-]+\.maas\.aliyuncs\.com$')
            .hasMatch(uri.host)) {
      return dashScope;
    }
    return switch (uri.host) {
      'api.deepseek.com' when base.isEmpty || base == '/v1' => deepSeek,
      'api.openai.com' when base.isEmpty || base == '/v1' => openAI,
      'openrouter.ai' when base == '/api/v1' => openRouter,
      'router.requesty.ai' when base == '/v1' => requesty,
      'dashscope.aliyuncs.com' ||
      'dashscope-intl.aliyuncs.com' ||
      'dashscope-us.aliyuncs.com' when base == '/compatible-mode/v1' =>
        dashScope,
      'ark.cn-beijing.volces.com' when base == '/api/v3' => ark,
      _ => null,
    };
  }

  static SearchApi? forProvider(AiProvider? p) {
    if (p == null || !p.enabled) return null;
    final api = identify(p.url, p.protocol);
    return api != null && api.supports(p.model.trim()) ? api : null;
  }

  String? get suggestion => switch (this) {
    deepSeek => 'deepseek-flash',
    openAI => 'gpt-5.4-mini',
    claude => 'claude-sonnet-4-6',
    gemini => 'gemini-3.8-flash',
    dashScope => 'qwen-plus',
    _ => null,
  };

  bool supports(String model) {
    if (model.isEmpty) return false;
    return switch (this) {
      deepSeek => model == 'deepseek-flash',
      openAI =>
        RegExp(r'^(gpt-(5|6)|o3|o4-mini)([.-]|$)').hasMatch(model) &&
            !RegExp('nano|audio|realtime|transcribe|image|deep-research|codex')
                .hasMatch(model),
      claude => RegExp(r'^claude-(sonnet|opus|haiku)-[45]').hasMatch(model),
      gemini =>
        RegExp(r'^gemini-(2\.5|[3-9])[a-zA-Z0-9.-]*$').hasMatch(model) &&
            !model.contains('image'),
      dashScope =>
        RegExp(r'^qwen(-plus|-flash|-max|3\.|3-|[4-9])').hasMatch(model) &&
            !RegExp('omni|realtime|embed|instruct|rerank').hasMatch(model),
      ark => model.startsWith('doubao-') || model.startsWith('ep-'),
      openRouter || requesty => true, // Availability also depends on the route.
    };
  }

  bool canThink(String model) =>
      supports(model) &&
      switch (this) {
        deepSeek => true,
        openAI =>
          !model.contains('search') &&
              !model.contains('chat') &&
              !model.contains('-pro'),
        claude => RegExp(
          r'^claude-((sonnet|opus)-4-[6-9]|(opus|haiku)-5)',
        ).hasMatch(model),
        gemini => RegExp(r'^gemini-[34][.-]').hasMatch(model),
        dashScope => RegExp(
          r'^qwen(-(plus|flash)(-latest)?$|3\.[5-8]-(plus|flash|max)|4-max)',
        ).hasMatch(model),
        ark => RegExp(r'^doubao-seed-(2-[01]-|evolving)').hasMatch(model),
        _ => false,
      };

  // Google Search suggestions must accompany the original grounded response.
  // The paginated reader renders only translated strings.
  bool get supportsBatches => this != gemini;
}

class SearchFailure implements Exception {
  const SearchFailure([this.status]);
  final int? status;
}

/// One user-authorized request. Deliberately has no agent, local tools,
/// redirects, cross-provider fallback or automatic retries.
class HostedSearch {
  HostedSearch(this.provider, this.mode, {this._client});
  final AiProvider provider;
  final SearchMode mode;
  final Dio? _client;
  final _cancel = CancelToken();
  bool get cancelled => _cancel.isCancelled;
  void cancel() => _cancel.cancel();

  Future<WebAnswer> ask(
    List<ChatMessage> messages, {
    ReadingJob? request,
  }) async {
    if (request != null && request.provider != provider) {
      throw const SearchFailure();
    }
    final api = SearchApi.forProvider(provider);
    final model = provider.model.trim();
    final key = provider.currentApiKey?.trim() ?? '';
    final deep = mode == SearchMode.deep;
    if (api == null ||
        mode == SearchMode.off ||
        cancelled ||
        key.isEmpty ||
        key == 'YOUR_API_KEY' ||
        deep && !api.canThink(model)) {
      throw const SearchFailure();
    }

    final system = <String>[];
    final turns = <Map<String, String>>[];
    for (final message in messages) {
      if (message is SystemChatMessage) {
        system.add(message.contentAsString);
      } else if (message is HumanChatMessage || message is AIChatMessage) {
        final human = message is HumanChatMessage;
        final text = human
            ? message.contentAsString
            : splitReasoningEnvelope(message.contentAsString).answerContent;
        if (text.trim().isNotEmpty) {
          turns.add({'role': human ? 'user' : 'assistant', 'content': text});
        }
      }
    }
    if (turns.isEmpty || turns.last['role'] != 'user') {
      throw const SearchFailure();
    }
    final input = [
      if (system.isNotEmpty) {'role': 'system', 'content': system.join('\n\n')},
      ...turns,
    ];
    final url = Uri.parse(provider.url.trim());
    final headers = <String, String>{'Authorization': 'Bearer $key'};
    final body = <String, dynamic>{'model': model, 'messages': input};
    var path = url.path
        .replaceFirst(RegExp(r'/(chat/completions|responses)/?$'), '')
        .replaceFirst(RegExp(r'/$'), '');
    path = '$path/chat/completions';
    switch (api) {
      case SearchApi.deepSeek:
        body['tools'] = [
          {'type': 'deepseek_web_search'},
        ];
        body['thinking'] = {'type': deep ? 'enabled' : 'disabled'};
        if (deep) body['reasoning_effort'] = 'high';
      case SearchApi.openAI when model.contains('search'):
        path = '/v1/chat/completions';
        body['web_search_options'] = {};
      case SearchApi.openAI || SearchApi.ark:
        path = api == SearchApi.ark ? '/api/v3/responses' : '/v1/responses';
        body.remove('messages');
        body['input'] = input;
        body['tools'] = [
          {'type': 'web_search'},
        ];
        body['store'] = false;
        if (api == SearchApi.ark && api.canThink(model)) {
          body['thinking'] = {'type': deep ? 'enabled' : 'disabled'};
        } else if (api.canThink(model)) {
          body['reasoning'] = {'effort': deep ? 'high' : 'low'};
        }
      case SearchApi.dashScope:
        body['enable_search'] = true;
        if (api.canThink(model)) body['enable_thinking'] = deep;
        body['search_options'] = {'enable_source': true};
      case SearchApi.openRouter:
        body['tools'] = [
          {
            'type': 'openrouter:web_search',
            'parameters': {'max_results': 3},
          },
        ];
      case SearchApi.requesty:
        body['tools'] = [
          {'type': 'web_search'},
        ];
      case SearchApi.claude:
        path = '/v1/messages';
        headers
          ..clear()
          ..addAll({'x-api-key': key, 'anthropic-version': '2023-06-01'});
        body['messages'] = turns;
        if (system.isNotEmpty) body['system'] = system.join('\n\n');
        body['max_tokens'] = 8192;
        if (deep) {
          body['thinking'] = {'type': 'adaptive'};
          body['output_config'] = {'effort': 'high'};
        }
        body['tools'] = [
          {'type': 'web_search_20250305', 'name': 'web_search', 'max_uses': 3},
        ];
      case SearchApi.gemini:
        path = '/v1beta/models/$model:generateContent';
        headers
          ..clear()
          ..['x-goog-api-key'] = key;
        body.clear();
        if (system.isNotEmpty) {
          body['systemInstruction'] = {
            'parts': [
              {'text': system.join('\n\n')},
            ],
          };
        }
        body['contents'] = [
          for (final t in turns)
            {
              'role': t['role'] == 'assistant' ? 'model' : 'user',
              'parts': [
                {'text': t['content']},
              ],
            },
        ];
        body['tools'] = [
          {'google_search': {}},
        ];
        if (api.canThink(model)) {
          body['generationConfig'] = {
            'thinkingConfig': {'thinkingLevel': deep ? 'high' : 'low'},
          };
        }
    }

    final job =
        request ??
        ReadingJob(
          provider,
          grants: {ReadingGrant.web},
          active: () => !cancelled,
        );
    await job.before(messages, ReadingGrant.web);
    if (cancelled || !job.current) throw const SearchFailure();
    final dio =
        _client ??
        Dio(BaseOptions(connectTimeout: const Duration(seconds: 20)));
    try {
      final response = await dio.postUri<Object?>(
        url.replace(path: path),
        data: body,
        cancelToken: _cancel,
        options: Options(
          headers: headers,
          followRedirects: false,
          sendTimeout: const Duration(seconds: 30),
          receiveTimeout: const Duration(minutes: 3),
          responseType: ResponseType.json,
        ),
      );
      if (!job.current || cancelled || response.data is! Map) {
        throw const SearchFailure();
      }
      return WebAnswer.parse(
        response.data as Map,
        allowGoogleSuggestions: api == SearchApi.gemini,
      );
    } on DioException catch (e) {
      throw SearchFailure(e.response?.statusCode);
    } catch (_) {
      throw const SearchFailure();
    } finally {
      if (_client == null) dio.close(force: true);
    }
  }
}
