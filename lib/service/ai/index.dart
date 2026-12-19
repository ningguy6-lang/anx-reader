import 'dart:async';

import 'package:anx_reader/service/ai/model_gateway.dart';

import 'dart:io';

import 'package:anx_reader/models/ai_provider.dart';
import 'package:anx_reader/providers/ai_providers.dart';
import 'package:anx_reader/service/ai/langchain_registry.dart';
import 'package:anx_reader/service/ai/langchain_runner.dart';
import 'package:anx_reader/utils/ai_reasoning_parser.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:langchain_core/chat_models.dart';
import 'package:langchain_core/prompts.dart';

/// A request uses a single, explicit model and endpoint. Never retry a failed
/// request with a different service, provider or set of enabled tools.
Stream<String> aiGenerateStream(
  List<ChatMessage> messages, {
  String? identifier,
  AiProvider? recipient,
  ReadingJob? job,
  ReadingGrant grant = ReadingGrant.input,
  bool regenerate = false,
  bool useAgent = false,
  List<String> toolIds = const [],
  WidgetRef? ref,
  CancelableLangchainRunner? runner,
}) async* {
  final run = runner ?? CancelableLangchainRunner();
  if (run.cancelled) return;
  final provider = ModelGateway.lock(
    job?.provider ??
        recipient ??
        ModelGateway.resolve(
          providers: ref?.read(aiProvidersProvider),
          id: identifier,
        ),
  );
  if (recipient != null && provider != recipient) throw StateError('接收方已更改');
  final request =
      job ??
      ReadingJob(
        provider,
        grants: {grant, if (useAgent) ReadingGrant.tools},
        active: () => !run.cancelled,
        tools: toolIds,
        maxCalls: useAgent ? 24 : 1,
      );
  request.require(grant);
  final allowed = request.tools;
  if (useAgent &&
      (allowed.isEmpty ||
          ref == null ||
          !request.grants.contains(ReadingGrant.tools))) {
    throw StateError('请明确授权本次使用的工具');
  }
  final registry = LangchainAiRegistry(
    ref,
    toolIds: allowed,
    job: request,
    cancelled: () => run.cancelled || !request.current,
  );
  final settings = ModelGateway.config(provider);
  final sanitized = _sanitizeMessagesForPrompt(messages);
  if (sanitized.isEmpty || (useAgent && sanitized.last is! HumanChatMessage)) {
    throw StateError('请输入问题');
  }
  if (!useAgent) request.prepare(sanitized, grant);
  if (run.cancelled || !request.current) return;
  final pipeline = registry.resolveByProtocol(
    provider.protocol,
    settings,
    useAgent: useAgent,
  );
  final stream = useAgent
      ? run.streamAgent(
          model: pipeline.model,
          beforeCall: (round) async =>
              request.prepare(round, ReadingGrant.tools),
          tools: pipeline.tools,
          history: sanitized.take(sanitized.length - 1).toList(),
          input: (sanitized.last as HumanChatMessage).contentAsString,
          systemMessage: pipeline.systemMessage,
        )
      : run.stream(model: pipeline.model, prompt: PromptValue.chat(sanitized));
  var output = '';
  try {
    await for (final chunk in stream) {
      if (!request.current && job != null) return;
      output = chunk;
      yield chunk;
    }
    if (output.trim().isEmpty) throw StateError('模型未返回内容');
  } catch (error) {
    throw StateError(_mapError(error));
  } finally {
    run.cancel();
  }
}

String _mapError(Object error) {
  final base = 'Error: ';

  if (error is TimeoutException) {
    return '${base}Request timed out';
  }

  if (error is SocketException) {
    return '${base}Network error: ${error.message}';
  }

  final message = error.toString().toLowerCase();

  if (message.contains('401') ||
      message.contains('unauthorized') ||
      message.contains('invalid api key')) {
    return '${base}Authentication failed. Please verify API key.';
  }

  if (message.contains('429') || message.contains('rate limit')) {
    return '${base}Rate limit reached. Try again later.';
  }

  if (message.contains('timeout')) {
    return '${base}Request timed out';
  }

  if (message.contains('network') ||
      message.contains('socket') ||
      message.contains('failed host lookup')) {
    return '${base}Network error';
  }

  if (error is TypeError ||
      message.contains("is not a subtype of type 'string'") ||
      (message.contains('null') && message.contains('string'))) {
    return '${base}Provider returned an unexpected response. '
        'Check that the URL, protocol, and model match the API '
        '(Claude-compatible endpoints must return Anthropic-shaped messages).';
  }

  return '模型请求未完成，请检查预算和服务设置。';
}

List<ChatMessage> _sanitizeMessagesForPrompt(List<ChatMessage> messages) {
  return messages
      .map((message) {
        if (message is AIChatMessage) {
          if (message.reasoningContent.isNotEmpty) {
            return AIChatMessage(
              content: message.content,
              toolCalls: message.toolCalls,
            );
          }
          final plainText = reasoningContentToPlainText(message.content);
          if (plainText == message.content) {
            return message;
          }
          return AIChatMessage(
            content: plainText,
            toolCalls: message.toolCalls,
          );
        }
        return message;
      })
      .toList(growable: false);
}
