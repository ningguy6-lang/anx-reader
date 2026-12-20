import 'package:anx_reader/models/ai_provider.dart';
import 'package:anx_reader/service/ai/model_gateway.dart';
import 'package:anx_reader/service/reading/reading_session.dart';
import 'package:anx_reader/service/ai/langchain_runner.dart';
import 'package:uuid/uuid.dart';
import 'package:anx_reader/providers/ai_history.dart';
import 'package:anx_reader/providers/ai_providers.dart';
import 'package:anx_reader/service/ai/ai_history.dart';
import 'package:anx_reader/service/ai/hosted_search.dart';
import 'package:anx_reader/service/ai/web_answer.dart';
import 'package:anx_reader/service/ai/index.dart';
import 'package:anx_reader/utils/ai_reasoning_parser.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:langchain_core/chat_models.dart';

part 'ai_chat.g.dart';

/// The same immutable destination and permissions drive preview and execution.
/// Chat history is local display state. Only the composed message is sent.
class ChatDelivery {
  ChatDelivery(
    this.provider, {
    this.mode = SearchMode.off,
    List<String> tools = const [],
    this.selection = false,
    this.reader,
    List<SourceRange> quotes = const [],
  }) : tools = List.unmodifiable(tools),
       quotes = List.unmodifiable(quotes) {
    if ((quotes.isNotEmpty && (!selection || reader == null)) ||
        !provider.canSend ||
        (tools.isNotEmpty && (selection || mode != SearchMode.off))) {
      throw StateError('发送范围或模型无效');
    }
  }
  final AiProvider provider;
  final SearchMode mode;
  final bool selection;
  final SourceReader? reader;
  final List<SourceRange> quotes;
  final List<String> tools;
  String get recipient =>
      '${provider.title} · ${provider.model.trim()} · ${Uri.parse(provider.url.trim()).origin}';
  String get preview => '$recipient\n$scopeDescription';
  String get scopeDescription {
    if (tools.isNotEmpty) {
      return '不附聊天历史 · 可回传所选工具的结果';
    }
    return '仅发送本次输入，不附历史 · 不读取书库'
        '${mode == SearchMode.off ? '' : ' · 联网搜索'}';
  }

  Object get scope => (
    provider.id,
    provider.url,
    provider.protocol,
    provider.model,
    mode,
    selection,
    tools.join(','),
  );
}

class _ChatTask {
  _ChatTask(this.search, this.owner);
  final Object? owner;
  final HostedSearch? search;
  final runner = CancelableLangchainRunner();
  List<ChatMessage>? previous;
  bool stopped = false;
  void stop() {
    stopped = true;
    runner.cancel();
    search?.cancel();
  }
}

@Riverpod(keepAlive: true)
class AiChat extends _$AiChat {
  String? _currentSessionId;
  Object? _scope;
  _ChatTask? _task;

  @override
  FutureOr<List<ChatMessage>> build() {
    ref.onDispose(() => _task?.stop());
    return const [];
  }

  void stop({Object? owner}) {
    if (owner != null && !identical(_task?.owner, owner)) return;
    final task = _task;
    _task = null;
    task?.stop();
    if (task?.previous case final previous?) state = AsyncData(previous);
  }

  Stream<List<ChatMessage>> sendMessageStream(
    String message,
    WidgetRef? widgetRef,
    bool isRegenerate, {
    HostedSearch? search,
    ChatDelivery? delivery,
    Object? owner,
  }) {
    final provider =
        delivery?.provider ??
        search?.provider ??
        widgetRef?.read(aiProvidersProvider.notifier).getSelectedProvider();
    if (provider == null || message.trim().isEmpty) {
      return Stream.error(StateError('请检查输入、服务和模型'));
    }
    final plan =
        delivery ??
        ChatDelivery(provider, mode: search?.mode ?? SearchMode.off);
    if (search != null &&
        (search.provider != plan.provider || search.mode != plan.mode)) {
      return Stream.error(StateError('接收方与预览不一致'));
    }
    stop();
    if (_scope != plan.scope || plan.selection) {
      _currentSessionId = null;
      state = const AsyncData([]);
    }
    _scope = plan.scope;
    final task = _task = _ChatTask(
      search ??
          (plan.mode == SearchMode.off
              ? null
              : HostedSearch(provider, plan.mode)),
      owner,
    );
    final id = _currentSessionId ??= const Uuid().v4();
    return _send(task, id, plan, message, widgetRef, isRegenerate);
  }

  Stream<List<ChatMessage>> _send(
    _ChatTask task,
    String id,
    ChatDelivery plan,
    String message,
    WidgetRef? widgetRef,
    bool regenerate,
  ) async* {
    bool active() =>
        ref.mounted &&
        identical(_task, task) &&
        !task.stopped &&
        _currentSessionId == id &&
        task.search?.cancelled != true;
    if (!active()) return;
    final provider = plan.provider;
    final history = ref.read(aiHistoryProvider.notifier);
    final quotes = plan.quotes
        .where((q) => SourceRange.normalize(message).contains(q.text))
        .toList();
    final grant = plan.selection ? ReadingGrant.selection : ReadingGrant.input;
    final job = ReadingJob(
      provider,
      grants: {
        grant,
        if (plan.tools.isNotEmpty) ReadingGrant.tools,
        if (plan.mode != SearchMode.off) ReadingGrant.web,
      },
      tools: plan.tools,
      maxCalls: plan.tools.isEmpty ? 1 : 24,
      active: active,
    );
    final previous = List<ChatMessage>.of(state.value ?? const []);
    task.previous = previous;
    final visible = List<ChatMessage>.of(previous);
    if (regenerate &&
        visible.length >= 2 &&
        visible[visible.length - 2] is HumanChatMessage) {
      visible.removeRange(visible.length - 2, visible.length);
    }
    final outgoing = [ChatMessage.humanText(message)];
    final base = [...visible, ...outgoing];
    final now = DateTime.now().millisecondsSinceEpoch;
    List<ChatMessage> result = [...base, ChatMessage.ai('')];
    final origins = [
      for (final origin
          in history.findById(id)?.origins ?? const <TurnOrigin>[])
        if (origin.index < visible.length) origin,
      TurnOrigin(
        base.length,
        provider.id,
        provider.model,
        plan.recipient,
        [grant.name, plan.mode.name, ...plan.tools].join(' · '),
        quotes,
      ),
    ];
    AiChatHistoryEntry entry(bool complete) => AiChatHistoryEntry(
      id: id,
      serviceId: provider.id,
      model: provider.model,
      createdAt: history.findById(id)?.createdAt ?? now,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
      messages: result,
      origins: origins,
      completed: complete,
      isCurrent: active,
    );
    try {
      for (final q in quotes) {
        if (!await plan.reader!.matches(q)) throw StateError('引文版本不匹配');
        if (!active()) return;
      }
      state = AsyncData(result);
      yield result;
      if (!active()) return;
      if (task.search case final search?) {
        final answer = await search.ask(outgoing, request: job);
        if (!active()) return;
        result = [...base, WebChatMessage(answer)];
        state = AsyncData(result);
        yield result;
      } else {
        await for (final chunk in aiGenerateStream(
          outgoing,
          recipient: job.provider,
          job: job,
          grant: grant,
          useAgent: plan.tools.isNotEmpty,
          toolIds: plan.tools,
          ref: widgetRef,
          runner: task.runner,
        )) {
          if (!active()) return;
          result = [...base, assistantMessageFromDisplayContent(chunk)];
          state = AsyncData(result);
          yield result;
          if (!active()) return;
        }
      }
      if (!active()) return;
      await history.upsert(entry(true));
      if (active() && provider.apiKeys.length > 1) {
        ref
            .read(aiProvidersProvider.notifier)
            .advanceKeyIndex(provider.id, sent: provider);
      }
    } catch (_) {
      if (!active()) return;
      state = AsyncData(previous);
      if (task.search == null) await history.upsert(entry(false));
      if (active()) rethrow;
    } finally {
      if (identical(_task, task)) {
        _task = null;
        task.stop();
      }
    }
  }

  void clear() {
    stop();
    _scope = null;
    _currentSessionId = null;
    state = const AsyncData([]);
  }

  void loadHistoryEntry(AiChatHistoryEntry entry) {
    stop();
    _scope = null;
    _currentSessionId = entry.id;
    state = AsyncData(List.of(entry.messages));
  }

  String? currentSessionId() => _currentSessionId;
}
