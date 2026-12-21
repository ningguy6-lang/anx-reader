import 'dart:async';
import 'dart:convert';

import 'package:anx_reader/utils/ai_reasoning_parser.dart';
import 'package:langchain/langchain.dart';

class CancelableLangchainRunner {
  static const String thinkTag = '<think/>';
  StreamSubscription<ChatResult>? _subscription;

  bool _cancelled = false;
  bool _released = false;
  StreamController<String>? _output;
  BaseChatModel? _model;
  Completer<void>? _round;
  bool get cancelled => _cancelled;

  void cancel() {
    _cancelled = true;
    final round = _round;
    if (round != null && !round.isCompleted) round.complete();
    final output = _output;
    if (output != null && !output.isClosed) unawaited(output.close());
    unawaited(_release());
  }

  void _attach(BaseChatModel model, StreamController<String> output) {
    if (_model != null) throw StateError('Use a new runner for each request');
    _model = model;
    _output = output;
    output.onCancel = cancel;
    if (_cancelled) cancel();
  }

  Future<void> _release() async {
    if (_released || _model == null) return;
    _released = true;
    final sub = _subscription;
    _subscription = null;
    // An async generator may wait for its HTTP response before cancelling.
    // Release the transport immediately, even when that response never comes.
    await _closeModel(_model!);
    try {
      await sub?.cancel();
    } catch (_) {
      // The transport was already closed.
    }
  }

  Stream<String> stream({
    required BaseChatModel model,
    required PromptValue prompt,
  }) {
    String thinkBuffer = '';
    String answerBuffer = '';
    bool reasoningDetected = false;
    bool answerPhaseStarted = false;

    late StreamController<String> controller;
    controller = StreamController<String>(
      onListen: () {
        if (_cancelled) return;
        late final Stream<ChatResult> source;
        try {
          source = model.stream(prompt);
        } catch (error, stack) {
          controller.addError(error, stack);
          unawaited(controller.close());
          return;
        }
        _subscription = source.listen(
          (event) {
            if (_cancelled) return;
            final rawChunk = event.output.content;
            final reasoningChunk = event.output.reasoningContent;
            if (rawChunk.isEmpty && reasoningChunk.isEmpty) {
              return;
            }

            if (reasoningChunk.isNotEmpty) {
              reasoningDetected = true;
              thinkBuffer += reasoningChunk;
            }

            var contentChunk = rawChunk;
            if (contentChunk.isNotEmpty && _isThinkChunk(contentChunk)) {
              reasoningDetected = true;
              thinkBuffer += _cleanThinkChunk(contentChunk);
              contentChunk = '';
            }

            if (contentChunk.isNotEmpty) {
              if (reasoningDetected && !answerPhaseStarted) {
                if (contentChunk.trim().isEmpty) {
                  thinkBuffer += contentChunk;
                } else {
                  answerPhaseStarted = true;
                  answerBuffer += contentChunk;
                }
              } else {
                answerBuffer += contentChunk;
              }
            }

            final aggregated = reasoningDetected
                ? composeReasoningEnvelope(
                    answerContent: answerBuffer,
                    reasoningContent: thinkBuffer.trim(),
                  )
                : answerBuffer;

            if (!controller.isClosed) {
              controller.add(aggregated);
            }
          },
          onError: (Object error, StackTrace stackTrace) {
            if (!controller.isClosed) {
              controller.addError(error, stackTrace);
              unawaited(controller.close());
            }
          },
          onDone: () {
            if (!controller.isClosed) unawaited(controller.close());
          },
          cancelOnError: true,
        );
      },
    );
    _attach(model, controller);
    return controller.stream;
  }

  Stream<String> streamAgent({
    required BaseChatModel model,
    required List<Tool> tools,
    required List<ChatMessage> history,
    required String input,
    ChatMessage? systemMessage,
    int maxIterations = 120,
    Future<void> Function(List<ChatMessage>)? beforeCall,
    void Function()? beforeTool,
  }) {
    final controller = StreamController<String>();

    controller.onListen = () async {
      if (_cancelled) return;
      final parser = const ToolsAgentOutputParser();
      final toolMap = <String, Tool>{
        for (final tool in tools) tool.name: tool,
        ExceptionTool.toolName: ExceptionTool(),
      };
      final toolSpecs = tools.cast<ToolSpec>().toList(growable: false);
      final steps = <AgentStep>[];
      final timeline = <_ReasoningItem>[];
      // String? pendingThought;
      var iterations = 0;

      void emit() {
        if (_cancelled || controller.isClosed) return;
        controller.add(_composeAgentPayload(timeline: timeline));
      }

      void appendThinkingChunk(String text) {
        if (timeline.isNotEmpty &&
            timeline.last.type == _ReasoningItemType.think) {
          timeline.last.appendText(text);
        } else {
          timeline.add(_ReasoningItem.think(text));
        }
      }

      void appendReplyChunk(String text) {
        if (timeline.isNotEmpty &&
            timeline.last.type == _ReasoningItemType.reply) {
          timeline.last.appendText(text);
        } else {
          timeline.add(_ReasoningItem.reply(text));
        }
      }

      List<ChatMessage> buildScratchpad() {
        final scratchpad = <ChatMessage>[];
        final seenLogs = <int>{};

        for (final step in steps) {
          for (final logMessage in step.action.messageLog) {
            final key = identityHashCode(logMessage);
            if (seenLogs.add(key)) {
              scratchpad.add(logMessage);
            }
          }

          scratchpad.add(
            ChatMessage.tool(
              toolCallId: step.action.id,
              content: step.observation,
            ),
          );
        }

        return scratchpad;
      }

      List<ChatMessage> buildConversation() {
        return <ChatMessage>[
          if (systemMessage != null) systemMessage,
          ...history,
          ChatMessage.humanText(input),
          ...buildScratchpad(),
        ];
      }

      var streamFailed = false;

      try {
        while (!_cancelled &&
            iterations < maxIterations &&
            !controller.isClosed) {
          final promptMessages = buildConversation();
          if (promptMessages.isEmpty) {
            throw StateError('Agent prompt messages cannot be empty');
          }

          if (beforeCall != null) await beforeCall(promptMessages);
          if (_cancelled || controller.isClosed) return;
          final prompt = PromptValue.chat(promptMessages);
          final options = model.defaultOptions.copyWith(tools: toolSpecs);

          ChatResult? aggregated;
          final completer = _round = Completer<void>();
          if (_cancelled) return;
          _subscription = model
              .stream(prompt, options: options)
              .listen(
                (chunk) {
                  if (_cancelled) return;
                  final normalizedChunk = _normalizeThinkChunk(chunk);

                  aggregated = aggregated == null
                      ? normalizedChunk
                      : aggregated!.concat(normalizedChunk);
                  final output = aggregated!.output;
                  final reasoningChunk =
                      normalizedChunk.output.reasoningContent;

                  if (reasoningChunk.isNotEmpty) {
                    appendThinkingChunk(reasoningChunk);
                    emit();
                  }

                  if (output.toolCalls.isEmpty) {
                    final textChunk = normalizedChunk.output.content;
                    if (textChunk.isNotEmpty) {
                      appendReplyChunk(textChunk);
                      emit();
                    }
                  }
                },
                onError: (Object error, StackTrace stack) {
                  streamFailed = true;
                  if (!controller.isClosed) {
                    controller.addError(error, stack);
                  }
                  if (!completer.isCompleted) {
                    completer.completeError(error, stack);
                  }
                },
                onDone: () {
                  _subscription = null;
                  if (!completer.isCompleted) {
                    completer.complete();
                  }
                },
                cancelOnError: true,
              );

          await completer.future;
          _round = null;
          if (_cancelled) return;

          if (aggregated == null) {
            throw StateError('Model returned no output');
          }

          final message = aggregated!.output;
          final hydratedMessage = _hydrateToolArguments(message);
          final actions = await parser.parseChatMessage(hydratedMessage);

          // if (message.toolCalls.isNotEmpty || pendingThought != null) {
          //   // pendingThought = null;
          // }

          var shouldStop = false;
          for (final action in actions) {
            if (_cancelled || controller.isClosed) return;
            if (action is AgentFinish) {
              shouldStop = true;
              break;
            }

            final agentAction = action as AgentAction;

            final tool = toolMap[agentAction.tool];
            if (tool == null) {
              throw Exception('Tool ${agentAction.tool} not found');
            }

            final toolStep = _ToolStep(
              action: agentAction,
              status: ToolStepStatus.pending,
            );
            timeline.add(_ReasoningItem.tool(toolStep));
            emit();

            try {
              final inputJson = agentAction.toolInput;
              String? message;
              late final dynamic toolInput;
              try {
                toolInput = tool.getInputFromJson(inputJson);
              } catch (e) {
                message = 'Invalid tool input: $e';
              }
              if (message != null) throw FormatException(message);
              // Give a stop from the pending-step callback priority over invocation.
              await Future<void>.delayed(Duration.zero);
              if (_cancelled) return;
              beforeTool?.call();
              final observation = await tool.invoke(toolInput);
              if (_cancelled) return;
              beforeTool?.call();
              final observationText = observation.toString();
              if (observationText.startsWith('{')) {
                Object? data;
                try {
                  data = jsonDecode(observationText);
                } on FormatException {
                  // Plain text from a tool can start with a brace.
                }
                if (data is Map && data['status'] == 'error') {
                  throw StateError('Tool failed');
                }
              }
              toolStep.status = ToolStepStatus.success;
              toolStep.output = observationText;
              toolStep.observation = observationText;
              emit();
              steps.add(
                AgentStep(action: agentAction, observation: observationText),
              );
            } catch (error) {
              if (_cancelled) return;
              toolStep.status = ToolStepStatus.failed;
              toolStep.error = 'Tool failed';
              emit();
              rethrow;
            }

            if (tool.returnDirect) {
              final direct = toolStep.output ?? '';
              appendReplyChunk(direct);
              emit();
              shouldStop = true;
              break;
            }
          }

          if (shouldStop) {
            break;
          }

          iterations += 1;
          await Future<void>.delayed(Duration.zero);
        }
        if (!_cancelled && iterations >= maxIterations) {
          throw StateError('Tool round limit reached');
        }
      } catch (error, stack) {
        if (!_cancelled && !controller.isClosed && !streamFailed) {
          controller.addError(error, stack);
        }
      } finally {
        await _release();
        if (!controller.isClosed) unawaited(controller.close());
      }
    };
    _attach(model, controller);
    return controller.stream;
  }

  ChatResult _normalizeThinkChunk(ChatResult chunk) {
    final content = _normalizeThinkText(chunk.output.content);
    final reasoningContent = _normalizeThinkText(chunk.output.reasoningContent);
    final output = AIChatMessage(
      content: content,
      reasoningContent: reasoningContent,
      toolCalls: chunk.output.toolCalls,
    );

    return ChatResult(
      output: output,
      usage: chunk.usage,
      id: chunk.id,
      finishReason: chunk.finishReason,
      metadata: chunk.metadata,
    );
  }

  String _normalizeThinkText(String text) {
    if (text.isEmpty || !_isThinkChunk(text)) {
      return text;
    }
    return _cleanThinkChunk(text);
  }

  String _composeAgentPayload({required List<_ReasoningItem> timeline}) {
    final buffer = StringBuffer();
    for (final item in timeline) {
      final tag = item.toTag();
      if (tag.isNotEmpty) {
        buffer.write(tag);
      }
    }
    return buffer.toString();
  }

  bool _isThinkChunk(String chunk) {
    return chunk.startsWith(thinkTag);
  }

  String _cleanThinkChunk(String chunk) {
    return chunk.substring(thinkTag.length);
  }

  AIChatMessage _hydrateToolArguments(AIChatMessage message) {
    if (message.toolCalls.isEmpty) {
      return message;
    }

    var mutated = false;
    final enrichedToolCalls = <AIChatMessageToolCall>[];

    for (final toolCall in message.toolCalls) {
      if (toolCall.arguments.isNotEmpty ||
          toolCall.argumentsRaw.trim().isEmpty) {
        enrichedToolCalls.add(toolCall);
        continue;
      }

      try {
        final decoded = jsonDecode(toolCall.argumentsRaw);
        if (decoded is Map<String, dynamic>) {
          enrichedToolCalls.add(
            AIChatMessageToolCall(
              id: toolCall.id,
              name: toolCall.name,
              argumentsRaw: toolCall.argumentsRaw,
              arguments: decoded,
            ),
          );
          mutated = true;
          continue;
        }
      } catch (_) {
        // Keep original tool call if decoding fails.
      }

      enrichedToolCalls.add(toolCall);
    }

    if (!mutated) {
      return message;
    }

    return AIChatMessage(
      content: message.content,
      reasoningContent: message.reasoningContent,
      toolCalls: enrichedToolCalls,
    );
  }

  Future<void> _closeModel(BaseChatModel model) async {
    try {
      model.close();
    } catch (_) {
      // ignore close errors
    }
  }
}

class _ToolStep {
  _ToolStep({required this.action, required this.status}) : observation = '';

  final AgentAction action;
  ToolStepStatus status;
  String observation;
  String? output;
  String? error;

  AgentStep toAgentStep() =>
      AgentStep(action: action, observation: observation);

  String toTag() {
    String? encode(String? value) {
      if (value == null || value.isEmpty) {
        return null;
      }
      final encoded = base64Encode(utf8.encode(value));
      return _escapeAttr(encoded);
    }

    final buffer = StringBuffer(
      '<tool-step name=\'${_escapeAttr(action.tool)}\' '
      "status='${status.name}'",
    );
    final inputEncoded = encode(jsonEncode(action.toolInput));
    if (inputEncoded != null) {
      buffer.write(" input_b64='$inputEncoded'");
    }
    final outputEncoded = encode(output);
    if (outputEncoded != null) {
      buffer.write(" output_b64='$outputEncoded'");
    }
    final errorEncoded = encode(error);
    if (errorEncoded != null) {
      buffer.write(" error_b64='$errorEncoded'");
    }
    buffer.write('/>');
    return buffer.toString();
  }
}

enum ToolStepStatus { pending, success, failed }

String _escapeAttr(String value) {
  return Uri.encodeComponent(value);
}

enum _ReasoningItemType { think, reply, tool }

class _ReasoningItem {
  _ReasoningItem.think(String text)
    : reply = text,
      toolStep = null,
      type = _ReasoningItemType.think;

  _ReasoningItem.reply(String text)
    : reply = text,
      toolStep = null,
      type = _ReasoningItemType.reply;

  _ReasoningItem.tool(this.toolStep)
    : reply = null,
      type = _ReasoningItemType.tool;

  String? reply;
  final _ToolStep? toolStep;
  final _ReasoningItemType type;

  void appendText(String text) {
    if (type != _ReasoningItemType.reply && type != _ReasoningItemType.think) {
      return;
    }
    reply = (reply ?? '') + text;
  }

  String toTag() {
    switch (type) {
      case _ReasoningItemType.think:
        final text = reply;
        if (text == null || text.isEmpty) {
          return '';
        }
        final encoded = base64Encode(utf8.encode(text));
        return "<think-block text_b64='${_escapeAttr(encoded)}'/>";
      case _ReasoningItemType.reply:
        final text = reply;
        if (text == null || text.isEmpty) {
          return '';
        }
        final encoded = base64Encode(utf8.encode(text));
        return "<reply text_b64='${_escapeAttr(encoded)}'/>";
      case _ReasoningItemType.tool:
        if (toolStep == null) {
          return '';
        }
        return toolStep!.toTag();
    }
  }
}
