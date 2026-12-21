import 'dart:async';
import 'dart:convert';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/enums/lang_list.dart';
import 'package:anx_reader/enums/ai_reasoning_effort.dart';
import 'package:anx_reader/service/ai/model_reasoning.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/models/ai_provider.dart';
import 'package:anx_reader/providers/ai_chat.dart';
import 'package:anx_reader/providers/ai_history.dart';
import 'package:anx_reader/service/ai/ai_history.dart';
import 'package:anx_reader/service/ai/hosted_search.dart';
import 'package:anx_reader/service/ai/privacy.dart';
import 'package:anx_reader/service/ai/model_gateway.dart';
import 'package:anx_reader/service/ai/web_answer.dart';
import 'package:anx_reader/service/translate/index.dart';
import 'package:anx_reader/service/translate/reading_translation.dart';
import 'package:anx_reader/service/translate/selection_translation.dart';
import 'package:anx_reader/widgets/ai/web_search.dart';
import 'package:anx_reader/widgets/reading_page/reading_translation_dialog.dart';
import 'package:anx_reader/widgets/context_menu/translation_menu.dart';
import 'package:anx_reader/enums/hint_key.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:langchain_core/chat_models.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'ai_permissions.dart';

const ds = AiProvider(
  id: 'custom',
  title: 'Test',
  url: 'https://api.deepseek.com/v1/chat/completions',
  protocol: AiProtocol.openai,
  model: 'deepseek-flash',
  apiKeys: [AiApiKey(id: 'a', key: 'fake-key')],
);
final gpt = ds.copyWith(
  url: 'https://api.openai.com/v1/chat/completions',
  model: 'gpt-5.4-mini',
);
final google = ds.copyWith(
  url: 'https://generativelanguage.googleapis.com',
  model: 'gemini-2.5-flash',
  protocol: AiProtocol.gemini,
);
const link = {
  'url': 'https://example.org/source',
  'title': 'Example',
  'end_index': 2,
};
Map chatReply(String text) => {
  'choices': [
    {
      'message': {
        'content': text,
        'reasoning_content': 'hidden',
        'annotations': [
          {'type': 'url_citation', 'url_citation': link},
        ],
      },
    },
  ],
};
const responses = {
  'output': [
    {'type': 'web_search_call', 'status': 'completed'},
    {
      'type': 'message',
      'content': [
        {
          'type': 'output_text',
          'text': 'OK',
          'annotations': [
            {'type': 'url_citation', ...link},
          ],
        },
      ],
    },
  ],
};
final turns = [
  ChatMessage.system('format'),
  ChatMessage.humanText('previous'),
  const AIChatMessage(content: 'answer', reasoningContent: 'do not share'),
  ChatMessage.humanText('question'),
];

Widget localize(Widget child) => MaterialApp(
  locale: const Locale('zh'),
  localizationsDelegates: L10n.localizationsDelegates,
  supportedLocales: L10n.supportedLocales,
  home: Scaffold(body: Center(child: child)),
);

class _History extends AiHistoryNotifier {
  @override
  Future<List<AiChatHistoryEntry>> build() async => [];
  @override
  Future<void> upsert(AiChatHistoryEntry entry) async {
    state = AsyncData([
      AiChatHistoryEntry.fromJson(jsonDecode(jsonEncode(entry.toJson()))),
    ]);
  }
}

extension on HostedSearch {
  Future<WebAnswer> askInput(List<ChatMessage> input) async {
    final ReadingJob job;
    try {
      job = ReadingJob(
        provider,
        grants: {ReadingGrant.input, ReadingGrant.web},
        active: () => !cancelled,
      );
    } on StateError {
      throw const SearchFailure();
    }
    return ask(input, request: job);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Dio dio;
  late List<RequestOptions> sent;
  late Map reply;
  late int status;
  HostedSearch search(AiProvider p, SearchMode mode) =>
      HostedSearch(p, mode, client: dio);
  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'locale': 'zh-CN',
      'aiRpm': 0,
      'aiPrivacy': privacyFixture({AiExtra.context}),
    });
    await Prefs().initPrefs();
    Prefs().saveAiProviders([ds]);
    Prefs().selectedAiService = ds.id;
    sent = [];
    reply = chatReply('书📚正文');
    status = 200;
    dio = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            sent.add(options);
            final response = Response(
              requestOptions: options,
              statusCode: status,
              data: reply,
            );
            if (status != 200) {
              handler.reject(
                DioException.badResponse(
                  statusCode: status,
                  requestOptions: options,
                  response: response,
                ),
              );
            } else {
              handler.resolve(response);
            }
          },
        ),
      );
  });
  tearDown(() => dio.close(force: true));
  final custom = ds.copyWith(
    id: '${customAiPrefix}proxy',
    url: 'https://example.invalid:8080/team/chat/completions?api-version=v3',
    model: 'private-alias',
  );

  test(
    'custom search pins URL and model, keeps chat effort and returns citations',
    () async {
      for (final url in [
        custom.url,
        'https://example.invalid/gateway/run?tenant=one',
        'https://api.openai.com/v1/chat/completions',
      ]) {
        final p = custom
            .copyWith(url: url)
            .chooseEffort(AiReasoningEffort.xhigh);
        final answer = await search(p, SearchMode.configured).askInput(turns);
        final request = sent.last;
        expect(request.uri.toString(), url);
        expect(request.followRedirects, isFalse);
        expect(request.headers['Authorization'], 'Bearer fake-key');
        expect(request.data['model'], 'private-alias');
        expect(request.data['web_search_options'], {});
        expect(request.data['reasoning_effort'], 'xhigh');
        expect(request.data['reasoning'], isNull);
        expect(request.data['tools'], isNull);
        expect(request.data['messages'].last['content'], 'question');
        expect(answer.sources.single.title, 'Example');
      }
      expect(sent, hasLength(3));
    },
  );

  test(
    'custom Responses and Claude use their own formats without rerouting',
    () async {
      final p = custom
          .copyWith(
            protocol: AiProtocol.responses,
            url: 'https://gateway.invalid:8080/dev/invoke?version=beta',
          )
          .chooseEffort(AiReasoningEffort.high);
      reply = responses;
      await search(p, SearchMode.configured).askInput(turns);
      expect(sent.single.uri.toString(), p.url);
      expect(sent.single.data['reasoning'], {'effort': 'high'});
      expect(sent.single.data['input'].last['content'], 'question');
      expect(sent.single.data['tools'], [
        {'type': 'web_search'},
      ]);
      expect(sent.single.data['web_search_options'], isNull);
      final claude = custom
          .copyWith(
            protocol: AiProtocol.claude,
            url: 'https://gateway.invalid:8080/run?version=beta',
          )
          .chooseEffort(AiReasoningEffort.medium);
      reply = {
        'content': [
          {
            'type': 'text',
            'text': 'ok',
            'citations': [link],
          },
        ],
      };
      final answer = await search(
        claude,
        SearchMode.configured,
      ).askInput(turns);
      expect(answer.sources.single.title, 'Example');
      final request = sent.last;
      expect(request.uri.toString(), claude.url);
      expect(request.headers['Authorization'], isNull);
      expect(request.headers['x-api-key'], 'fake-key');
      expect(request.data['tools'].single['type'], 'web_search_20250305');
      expect(request.data['system'], 'format');
      expect(request.data['output_config'], {'effort': 'medium'});
      expect(request.data['model'], claude.model);
      expect(sent, hasLength(2));
    },
  );

  test(
    'custom search does not forward malformed addresses or disabled search',
    () async {
      for (final p in [
        custom.copyWith(model: ''),
        custom.copyWith(enabled: false),
        custom.copyWith(url: 'https://proxy.invalid/chat?token=secret'),
        custom.copyWith(url: 'https://user@proxy.invalid/chat'),
        custom.copyWith(url: 'file:///invalid'),
      ]) {
        await expectLater(
          search(p, SearchMode.configured).askInput(turns),
          throwsA(isA<SearchFailure>()),
        );
      }
      await expectLater(
        search(custom, SearchMode.off).askInput(turns),
        throwsA(isA<SearchFailure>()),
      );
      expect(sent, isEmpty);
    },
  );

  test(
    'rejected search surfaces status and safe codes without resending',
    () async {
      final labels = await L10n.delegate.load(const Locale('zh'));
      for (final code in [400, 200, 403, 429]) {
        status = code;
        reply = {
          'error': {
            'code': 'unsupported_parameter',
            'message': 'fake-key PRIVATE NOTES',
          },
        };
        try {
          await search(custom, SearchMode.configured).askInput(turns);
          fail('Expected a rejection');
        } on SearchFailure catch (error) {
          final message = webSearchError(labels, error);
          expect(message, contains('HTTP $code'));
          expect(message, contains('unsupported_parameter'));
          expect(message, isNot(contains('fake-key')));
          expect(message, isNot(contains('PRIVATE')));
        }
      }
      status = 200;
      reply = {
        'content': [
          {
            'type': 'web_search_tool_result',
            'content': {
              'type': 'web_search_tool_result_error',
              'error_code': 'max_uses_exceeded',
            },
          },
          {'type': 'text', 'text': 'unverified'},
        ],
      };
      await expectLater(
        search(
          custom.copyWith(protocol: AiProtocol.claude),
          SearchMode.configured,
        ).askInput(turns),
        throwsA(
          isA<SearchFailure>().having(
            (e) => e.failure?.code,
            'tool error',
            'max_uses_exceeded',
          ),
        ),
      );
      expect(sent, hasLength(5));
    },
  );

  test(
    'configured web chat preserves model effort and provider wire format',
    () async {
      await search(ds, SearchMode.configured).askInput(turns);
      expect(sent.last.data, isNot(contains('thinking')));
      await search(
        ds.chooseEffort(AiReasoningEffort.none),
        SearchMode.configured,
      ).askInput(turns);
      expect(sent.last.data['thinking'], {'type': 'disabled'});
      expect(sent.last.data, isNot(contains('reasoning_effort')));
      await search(
        ds.chooseEffort(AiReasoningEffort.low),
        SearchMode.configured,
      ).askInput(turns);
      expect(sent.last.data['reasoning_effort'], 'low');
      expect(sent.last.data['tools'].single['type'], 'deepseek_web_search');
      reply = responses;
      await search(
        gpt.chooseEffort(AiReasoningEffort.xhigh),
        SearchMode.configured,
      ).askInput(turns);
      expect(sent.last.data['reasoning'], {'effort': 'xhigh'});
      expect(sent.last.data, isNot(contains('reasoning_effort')));
    },
  );

  test('DeepSeek ordinary vs deep use server search only, code point citations and clean history', () async {
    for (final mode in [SearchMode.standard, SearchMode.deep]) {
      final result = await search(ds, mode).askInput(turns);
      final request = sent.last;
      expect(request.uri.toString(), ds.url);
      expect(request.followRedirects, isFalse);
      expect(request.headers['Authorization'], 'Bearer fake-key');
      expect(jsonEncode(request.data), isNot(contains('do not share')));
      expect(request.data['tools'], [
        {'type': 'deepseek_web_search'},
      ]);
      expect(
        request.data['thinking']['type'],
        mode == SearchMode.deep ? 'enabled' : 'disabled',
      );
      expect(
        request.data['reasoning_effort'],
        mode == SearchMode.deep ? 'high' : null,
      );
      expect(request.data['web_search_options'], isNull);
      expect(request.data['response_format'], isNull);
      expect(result.text, '书📚正文');
      expect(result.markdown, '书📚 [【1】](https://example.org/source)正文');
      expect(result.sources.single.title, 'Example');
      expect(result.markdown, isNot(contains('hidden')));
    }
    expect(sent, hasLength(2));
  });

  test('Responses API and dedicated OpenAI chat search are distinct; Ark uses its own endpoint', () async {
    reply = responses;
    final result = await search(gpt, SearchMode.deep).askInput(turns);
    expect(result.sources.single.url.host, 'example.org');
    final o = sent.single;
    expect(o.uri.toString(), 'https://api.openai.com/v1/responses');
    expect(o.data['tools'], [
      {'type': 'web_search'},
    ]);
    expect(o.data['store'], false);
    expect(o.data['messages'], isNull);
    expect(o.data['input'].last['content'], 'question');
    expect(o.data['reasoning'], {'effort': 'high'});
    await search(gpt, SearchMode.standard).askInput(turns);
    expect(sent.last.data['reasoning'], {'effort': 'low'});
    await search(
      ds.copyWith(
        model: 'ep-test',
        url: 'https://ark.cn-beijing.volces.com/api/v3/chat/completions',
      ),
      SearchMode.standard,
    ).askInput(turns);
    expect(
      sent.last.uri.toString(),
      'https://ark.cn-beijing.volces.com/api/v3/responses',
    );
    expect(sent.last.data['reasoning'], isNull);
    reply = chatReply('OK');
    await search(
      gpt.copyWith(model: 'gpt-5-search-api'),
      SearchMode.standard,
    ).askInput(turns);
    expect(sent.last.uri.path, '/v1/chat/completions');
    expect(sent.last.data['web_search_options'], isEmpty);
    expect(sent.last.data['tools'], isNull);
  });

  test(
    'Claude handles citations and search failures inside HTTP 200',
    () async {
      final claude = ds.copyWith(
        url: 'https://api.anthropic.com/v1/messages',
        model: 'claude-sonnet-4-6',
        protocol: AiProtocol.claude,
      );
      reply = {
        'content': [
          {'type': 'thinking', 'thinking': 'private'},
          {
            'type': 'text',
            'text': 'OK',
            'citations': [link],
          },
        ],
      };
      final result = await search(claude, SearchMode.standard).askInput(turns);
      expect(result.text, 'OK');
      expect(result.sources.single.title, 'Example');
      final o = sent.single;
      expect(o.headers['x-api-key'], 'fake-key');
      expect(o.headers['Authorization'], isNull);
      expect(o.data['system'], 'format');
      expect(o.data['messages'].first['role'], 'user');
      expect(o.data['tools'].single['type'], 'web_search_20250305');
      reply = {
        'content': [
          {
            'type': 'web_search_tool_result',
            'content': {'type': 'web_search_tool_result_error'},
          },
          {'type': 'text', 'text': 'unverified'},
        ],
      };
      await expectLater(
        search(claude, SearchMode.standard).askInput(turns),
        throwsA(isA<SearchFailure>()),
      );
    },
  );

  test('Gemini excludes thoughts, uses Google search, and presents sources and suggestions', () async {
    reply = {
      'candidates': [
        {
          'content': {
            'parts': [
              {'text': '中文书'},
              {'thought': true, 'text': 'omit'},
            ],
          },
          'groundingMetadata': {
            'groundingChunks': [
              {
                'web': {'uri': link['url'], 'title': 'Source'},
              },
            ],
            'groundingSupports': [
              {
                'segment': {'endIndex': 6},
                'groundingChunkIndices': [0],
              },
            ],
            'searchEntryPoint': {
              'renderedContent': '<a href="https://example.org">find</a>',
            },
          },
        },
      ],
    };
    final result = await search(google, SearchMode.standard).askInput(turns);
    expect(result.text, '中文书');
    expect(result.markdown, startsWith('中文 [【1】]'));
    expect(result.sources.single.title, 'Source');
    expect(result.suggestions, contains('find'));
    final o = sent.single;
    expect(o.uri.path, '/v1beta/models/gemini-2.5-flash:generateContent');
    expect(o.headers['x-goog-api-key'], 'fake-key');
    expect(o.headers['Authorization'], isNull);
    expect(o.data['contents'][1]['role'], 'model');
    expect(o.data['systemInstruction']['parts'].single['text'], 'format');
    expect(o.data['tools'], [
      {'google_search': {}},
    ]);
  });

  test(
    'DashScope, OpenRouter and Requesty get only their own options',
    () async {
      for (final (endpoint, type) in [
        ('dashscope.aliyuncs.com/compatible-mode/v1', null),
        ('openrouter.ai/api/v1', 'openrouter:web_search'),
        ('router.requesty.ai/v1', 'web_search'),
      ]) {
        final p = ds.copyWith(
          model: 'qwen-plus',
          url: 'https://$endpoint/chat/completions',
        );
        await search(p, SearchMode.standard).askInput(turns);
        final request = sent.last;
        expect(request.uri.toString(), p.url);
        if (type == null) {
          expect(request.data['enable_search'], true);
          expect(request.data['tools'], isNull);
        } else {
          expect(request.data['tools'].single['type'], type);
          expect(request.data['enable_search'], isNull);
        }
      }
    },
  );
  test('off, incompatible endpoints, unsupported models and cancelled requests never send', () async {
    for (final p in [
      ds.copyWith(model: 'deepseek-chat'),
      ds.copyWith(apiKeys: []),
      ds.copyWith(enabled: false),
      ds.copyWith(url: 'http://api.deepseek.com'),
      ds.copyWith(url: 'https://api.deepseek.com.proxy.invalid/v1'),
      ds.copyWith(url: 'https://user@api.deepseek.com/v1'),
      ds.copyWith(url: 'https://api.deepseek.com/other'),
      ds.copyWith(url: 'https://api.deepseek.com/v1?key=x'),
      ds.copyWith(protocol: AiProtocol.claude),
      gpt.copyWith(model: 'gpt-4.1-nano'),
      google.copyWith(model: 'gemini-3/other'),
    ]) {
      await expectLater(
        search(p, SearchMode.standard).askInput(turns),
        throwsA(isA<SearchFailure>()),
      );
    }
    await expectLater(
      search(ds, SearchMode.off).askInput(turns),
      throwsA(isA<SearchFailure>()),
    );
    final job = search(ds, SearchMode.standard)..cancel();
    await expectLater(job.askInput(turns), throwsA(isA<SearchFailure>()));
    expect(sent, isEmpty);
  });
  test(
    'additional reasoning options use each model family’s native schema',
    () async {
      for (final (p, field, value) in [
        (
          ds.copyWith(
            url: 'https://api.anthropic.com/v1/messages',
            protocol: AiProtocol.claude,
            model: 'claude-sonnet-4-6',
          ),
          'thinking',
          {'type': 'adaptive'},
        ),
        (
          google.copyWith(model: 'gemini-4-hydrogen'),
          'generationConfig',
          {
            'thinkingConfig': {'thinkingLevel': 'high'},
          },
        ),
        (
          ds.copyWith(
            url: 'https://ark.cn-beijing.volces.com/api/v3',
            model: 'doubao-seed-2-1-pro-260915',
          ),
          'thinking',
          {'type': 'enabled'},
        ),
        (
          ds.copyWith(
            url: 'https://test.cn-beijing.maas.aliyuncs.com/compatible-mode/v1',
            model: 'qwen-plus',
          ),
          'enable_thinking',
          true,
        ),
      ]) {
        await search(p, SearchMode.deep).askInput(turns);
        expect(sent.last.data[field], value);
        expect(sent.last.data['reasoning_effort'], isNull);
      }
    },
  );
  test(
    'failure never retries, reroutes or returns raw API error text',
    () async {
      status = 429;
      reply = {'error': 'fake-key'};
      await expectLater(
        search(ds, SearchMode.deep).askInput(turns),
        throwsA(
          isA<SearchFailure>()
              .having((e) => e.status, 'status', 429)
              .having(
                (e) => e.toString(),
                'no secrets',
                isNot(contains('fake-key')),
              ),
        ),
      );
      expect(sent, hasLength(1));
    },
  );
  test('cancelling an in-flight search discards late responses', () async {
    final started = Completer<void>();
    final finish = Completer<void>();
    dio.interceptors.insert(
      0,
      InterceptorsWrapper(
        onRequest: (options, handler) async {
          started.complete();
          await finish.future;
          handler.next(options);
        },
      ),
    );
    final job = search(ds, SearchMode.standard);
    final pending = expectLater(
      job.askInput(turns),
      throwsA(isA<SearchFailure>()),
    );
    await started.future;
    job.cancel();
    finish.complete();
    await pending;
    expect(job.cancelled, true);
  });
  test('DeepSeek HTTP success does not mask failed searches, later successful steps work', () async {
    final calls = <Map>[
      {'type': 'deepseek_web_search', 'kind': 'search', 'status': 'failed'},
    ];
    reply = chatReply('result');
    reply['choices'].first['message']['server_tool_calls'] = [
      {'calls': calls, 'reasoning_content': 'internal'},
    ];
    await expectLater(
      search(ds, SearchMode.deep).askInput(turns),
      throwsA(isA<SearchFailure>()),
    );
    calls.add({
      'type': 'deepseek_web_search',
      'kind': 'search',
      'status': 'completed',
    });
    final answer = await search(ds, SearchMode.deep).askInput(turns);
    expect(answer.text, 'result');
    expect(answer.markdown, isNot(contains('internal')));
  });

  test('only clickable web URLs survive and unverified answers do not acquire fake sources', () {
    for (final url in [
      'file:///tmp/a',
      'javascript:alert(1)',
      'https://u@site.org',
      'anx:book',
      'https://example.org/a b',
    ]) {
      expect(webLink(url), isNull);
    }
    final result = WebAnswer.parse({
      'choices': [
        {
          'message': {'content': 'plain'},
        },
      ],
    });
    expect(result.sources, isEmpty);
    expect(result.markdown, 'plain');
    expect(() => WebAnswer.parse({'output': []}), throwsFormatException);
  });

  test(
    'web translation cannot send a selection when book access is off',
    () async {
      await Prefs().saveAiPrivacy({});
      final translation = SelectionTranslation(ds, null, searchFactory: search);
      addTearDown(translation.close);
      await expectLater(
        translation.translate(
          text: 'private',
          from: LangListEnum.auto,
          to: LangListEnum.english,
          scope: TranslationScope.web,
          onText: (_) {},
        ),
        throwsA(isA<AiPrivacyDenied>()),
      );
      expect(sent, isEmpty);
    },
  );

  test('selection and reading opt in independently with no extra context, preserving JSON', () async {
    Stream<String> never(AiProvider _, List<ChatMessage> __) =>
        throw StateError('no other requests');
    final selection = SelectionTranslation(ds, never, searchFactory: search);
    String selected = '';
    await selection.translate(
      text: 'river',
      from: LangListEnum.english,
      to: LangListEnum.simplifiedChinese,
      scope: TranslationScope.web,
      nearby: 'secret-context',
      onText: (v) => selected = v,
    );
    expect(selected, reply['choices'].first['message']['content']);
    expect(selection.webAnswer!.sources, hasLength(1));
    expect(jsonEncode(sent.single.data), isNot(contains('secret-context')));
    reply = chatReply('{"0":"河流","1":"河岸"}');
    const options = ReadingTranslationOptions(
      service: TranslateService.ai,
      to: LangListEnum.simplifiedChinese,
      quality: ReadingQuality.web,
    );
    final session = ReadingTranslationSession(
      options,
      model: TranslationModelSession(ds, never, searchFactory: search),
    );
    expect(await session.translate(['river', 'bank'], 'secret-context'), [
      '河流',
      '河岸',
    ]);
    expect(sent, hasLength(2));
    expect(session.sources.single.title, 'Example');
    expect(jsonEncode(sent.last.data), isNot(contains('secret-context')));
    expect(options.bridge(1)['context'], 0);
    await options.save(1);
    expect(ReadingTranslationOptions.load(1).quality, ReadingQuality.standard);
    reply = chatReply('bad json');
    await expectLater(session.translate(['bank'], 'x'), throwsFormatException);
    session.close();
    expect(
      () => ReadingTranslationSession(
        options,
        model: TranslationModelSession(google, never, searchFactory: search),
      ),
      throwsA(isA<SearchFailure>()),
    );
  });

  testWidgets(
    'chat uses one search call, persists only the inert answer and restores input state on error',
    (tester) async {
      late WidgetRef ref;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [aiHistoryProvider.overrideWith(_History.new)],
          child: localize(
            Consumer(
              builder: (ctx, r, _) {
                ref = r;
                r.watch(aiChatProvider);
                r.watch(aiHistoryProvider);
                return const SizedBox();
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final chat = ref.read(aiChatProvider.notifier);
      final sending = chat
          .sendMessageStream(
            'where?',
            ref,
            false,
            delivery: ChatDelivery(ds, selection: false, mode: SearchMode.deep),
            search: search(ds, SearchMode.deep),
          )
          .toList();
      await tester.pump(const Duration(seconds: 1));
      final streamed = await sending;
      expect(streamed.last.last, isA<WebChatMessage>());
      expect(sent, hasLength(1));
      final saved = ref.read(aiHistoryProvider).requireValue.single;
      expect(saved.completed, true);
      expect(saved.model, ds.model);
      expect(
        (saved.messages.last as WebChatMessage).answer.sources.single.title,
        'Example',
      );
      expect(jsonEncode(saved.toJson()), isNot(contains('hidden')));
      status = 403;
      final failed = expectLater(
        chat
            .sendMessageStream(
              'retry?',
              ref,
              false,
              delivery: ChatDelivery(
                ds,
                selection: false,
                mode: SearchMode.standard,
              ),
              search: search(ds, SearchMode.standard),
            )
            .toList(),
        throwsA(isA<SearchFailure>()),
      );
      await tester.pump(const Duration(seconds: 1));
      await failed;
      // Changing the search scope started an isolated conversation.
      expect(ref.read(aiChatProvider).requireValue, isEmpty);
      expect(ref.read(aiHistoryProvider).requireValue.single.id, saved.id);
      expect(sent, hasLength(2));
      await tester.pumpWidget(
        localize(WebAnswerView((saved.messages.last as WebChatMessage).answer)),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('Example · example.org'), findsOneWidget);
    },
  );

  testWidgets(
    'read-along requests separate confirmation even with a configured provider',
    (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          child: localize(
            const ReadingTranslationDialog(
              initial: ReadingTranslationOptions(
                service: TranslateService.ai,
                to: LangListEnum.simplifiedChinese,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final chip = find.byKey(const ValueKey('read-quality-web'));
      await tester.ensureVisible(chip);
      await tester.tap(chip);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('read-along-start')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('read-along-warning')), findsOneWidget);
      expect(find.textContaining('额外搜索费用'), findsWidgets);
      expect(sent, isEmpty);
    },
  );

  testWidgets('selection waits for consent before allowing web requests', (
    tester,
  ) async {
    Prefs().setShowHint(HintKey.aiDataSharingConsent, false);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          selectionModelProvider.overrideWithValue(
            (_, _) => Stream.value('translation'),
          ),
        ],
        child: localize(
          const TranslationMenu(
            content: 'text',
            decoration: BoxDecoration(),
            axis: Axis.horizontal,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('translate-scope')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('translate-scope-TranslationScope.web')),
    );
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('selection-web-confirm')), findsOneWidget);
    expect(sent, isEmpty);
  });

  testWidgets(
    'model migration is explicit, web scope is bound to provider and is reversible',
    (tester) async {
      var provider = ds.copyWith(model: 'deepseek-chat');
      SearchChoice? choice;
      await tester.pumpWidget(
        localize(
          StatefulBuilder(
            builder: (ctx, update) => WebSearchButton(
              provider: provider,
              choice: choice,
              switchModel: (value) =>
                  update(() => provider = provider.copyWith(model: value)),
              onChanged: (value) => update(() => choice = value),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> press(String key) async {
        await tester.tap(find.byKey(ValueKey(key)));
        await tester.pumpAndSettle();
      }

      await press('web-search');
      expect(find.textContaining('deepseek-flash'), findsOneWidget);
      expect(find.textContaining('额外计费'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(provider.model, 'deepseek-chat');
      expect(choice, isNull);
      await press('web-search');
      await press('web-deep');
      expect(provider.model, 'deepseek-flash');
      expect(provider.searchMode(choice), SearchMode.deep);
      expect(gpt.searchMode(choice), SearchMode.off);
      expect(provider.copyWith(id: 'other').searchMode(choice), SearchMode.off);
      await press('web-search');
      await press('web-off');
      expect(choice, isNull);
      expect(sent, isEmpty);
    },
  );
}
