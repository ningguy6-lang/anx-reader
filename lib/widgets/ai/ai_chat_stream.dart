import 'package:anx_reader/widgets/common/reader_component_theme.dart';
import 'package:anx_reader/widgets/common/reader_drawer.dart';
import 'package:anx_reader_ui/anx_ui.dart' as ui;

import 'dart:async';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/enums/hint_key.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/models/ai_provider.dart';
import 'package:anx_reader/models/ai_quick_prompt_chip.dart';
import 'package:anx_reader/page/reader_handle.dart';
import 'package:anx_reader/page/settings_page/ai.dart';
import 'package:anx_reader/page/settings_page/ai_privacy.dart';
import 'package:anx_reader/providers/ai_chat.dart';
import 'package:anx_reader/providers/ai_history.dart';
import 'package:anx_reader/providers/ai_providers.dart';
import 'package:anx_reader/service/ai/ai_history.dart';
import 'package:anx_reader/service/ai/ai_services.dart';
import 'package:anx_reader/service/ai/hosted_search.dart';
import 'package:anx_reader/service/ai/model_gateway.dart';
import 'package:anx_reader/service/ai/model_reasoning.dart';
import 'package:anx_reader/service/ai/privacy.dart';
import 'package:anx_reader/service/ai/quick_prompt_chips.dart';
import 'package:anx_reader/service/ai/tools/ai_tool_registry.dart';
import 'package:anx_reader/service/ai/web_answer.dart';
import 'package:anx_reader/service/reading/evidence_report.dart';
import 'package:anx_reader/service/reading/reading_session.dart';
import 'package:anx_reader/utils/ai_reasoning_parser.dart';
import 'package:anx_reader/utils/env_var.dart';
import 'package:anx_reader/utils/platform_utils.dart';
import 'package:anx_reader/utils/toast/common.dart';
import 'package:anx_reader/widgets/ai/model_picker_dialog.dart';
import 'package:anx_reader/widgets/ai/protocol_picker.dart';
import 'package:anx_reader/widgets/ai/provider_picker.dart';
import 'package:anx_reader/widgets/ai/request_error.dart';
import 'package:anx_reader/widgets/ai/thinking.dart';
import 'package:anx_reader/widgets/ai/tool_approval.dart';
import 'package:anx_reader/widgets/ai/tool_step_tile.dart';
import 'package:anx_reader/widgets/ai/tool_tiles/apply_book_tags_step_tile.dart';
import 'package:anx_reader/widgets/ai/tool_tiles/mindmap_step_tile.dart';
import 'package:anx_reader/widgets/ai/tool_tiles/organize_bookshelf_step_tile.dart';
import 'package:anx_reader/widgets/ai/web_search.dart';
import 'package:anx_reader/widgets/common/anx_button.dart';
import 'package:anx_reader/widgets/common/container/filled_container.dart';
import 'package:anx_reader/widgets/delete_confirm.dart';
import 'package:anx_reader/widgets/markdown/styled_markdown.dart';
import 'package:anx_reader/widgets/reading_page/evidence_sheet.dart';
import 'package:anx_reader/widgets/settings/setting_focus.dart';
import 'package:anx_reader/widgets/voice/recording.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:langchain_core/chat_models.dart';
import 'package:anx_reader/widgets/common/async_skeleton_wrapper.dart';

part 'chat_composer.dart';
part 'chat_header.dart';
part 'chat_messages.dart';
part 'chat_tasks.dart';

Color chatCardColor(ui.AnxTheme s, {bool isUser = false}) {
  final tone = s.ink ? s.panel : s.tint(isUser ? .10 : .025);
  return s.liquid ? tone.withValues(alpha: isUser ? .88 : .60) : tone;
}

class AiChatStream extends ConsumerStatefulWidget {
  const AiChatStream({
    super.key,
    this.initialMessage,
    this.bookKey,
    this.initialQuote,
    this.reading = false,
    this.onSheet = false,
    this.quickPromptChips = const [],
    this.trailing,
  });

  final String? initialMessage, bookKey;
  final SourceRange? initialQuote;
  // Local prompt suggestions only. Never attach the reading state to a request.
  final bool reading;
  final bool onSheet;
  final List<AiQuickPromptChip> quickPromptChips;
  final List<Widget>? trailing;

  @override
  ConsumerState<AiChatStream> createState() => AiChatStreamState();
}

class AiChatStreamState extends ConsumerState<AiChatStream> {
  final TextEditingController inputController = TextEditingController();
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  int _generation = 0;
  bool _selection = false;
  String? _selectionBookKey;
  ChatDelivery? _preview;
  ChatDelivery? _authorizedTools;
  AiChat? _chat;
  final _quotes = <SourceRange>[];
  void attachSelection(String text, {SourceRange? quote, String? bookKey}) {
    if (text.trim().isEmpty) return;
    if (quote != null) _quotes.add(quote);
    final draft = inputController.text;
    inputController.text = draft.isEmpty ? text : '$draft\n\n$text';
    inputController.selection = TextSelection.collapsed(
      offset: inputController.text.length,
    );
    setState(() {
      // History without a verified origin and mixed drafts must not
      // inherit the book that happens to be open now.
      _selectionBookKey = _selection && _selectionBookKey != bookKey
          ? null
          : bookKey;
      _selection = true;
      _pendingPrompt = null;
      _authorizedTools = null;
      _searchChoice = null;
    });
  }

  StreamSubscription<List<ChatMessage>>? _messageSubscription;
  final ScrollController _scrollController = ScrollController();
  bool _isStreaming = false;
  SearchChoice? _searchChoice;
  final _inputFocus = FocusNode();
  ChatPrompt? _pendingPrompt;
  double get _fontSize => Prefs().aiChatFontSize.clamp(10.0, 24.0);

  @override
  void initState() {
    super.initState();
    if (widget.initialQuote case final q?) _quotes.add(q);
    inputController.text = widget.initialMessage ?? '';
    _selection = inputController.text.isNotEmpty;
    _selectionBookKey = widget.bookKey;
    _scrollToBottom();
  }

  @override
  void dispose() {
    _abort();
    inputController.dispose();
    _inputFocus.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  AiProvider? _currentProvider(List<AiProvider> enabledProviders) {
    return ModelGateway.resolve(providers: enabledProviders);
  }

  void _onProviderSelected(String providerId) {
    if (_isStreaming) return;
    _authorizedTools = null;
    _searchChoice = null;
    ref.read(aiProvidersProvider.notifier).setSelectedProvider(providerId);
  }

  bool _scrollQueued = false;

  void _scrollToBottom({bool follow = false}) {
    if (_scrollQueued) return;
    // Let the reader scroll back through a long answer during generation.
    if (follow &&
        _scrollController.hasClients &&
        _scrollController.position.extentAfter > 48) {
      return;
    }
    _scrollQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollQueued = false;
      if (!mounted || !_scrollController.hasClients) return;
      final position = _scrollController.position;
      if (position.hasContentDimensions && position.extentAfter > 0) {
        _scrollController.jumpTo(position.maxScrollExtent);
      }
    });
  }

  Widget _buildHistoryDrawer(BuildContext context) {
    final historyState = ref.watch(aiHistoryProvider);
    return SafeArea(
      child: Column(
        children: [
          ListTile(
            title: Text(L10n.of(context).conversationHistory),
            trailing: DeleteConfirm(
              delete: () => _confirmClearHistory(context),
              deleteIcon: Icon(Icons.delete_sweep),
            ),
          ),
          Expanded(
            child: historyState.when(
              data: (items) {
                if (items.isEmpty) {
                  return Center(
                    child: Text(L10n.of(context).noConversationTip),
                  );
                }
                return ListView.separated(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  itemCount: items.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 6),
                  itemBuilder: (context, index) {
                    final entry = items[index];
                    return _buildHistoryTile(context, entry);
                  },
                );
              },
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (error, stack) =>
                  Center(child: Text(L10n.of(context).failedToLoadHistoryTip)),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHistoryTile(BuildContext context, AiChatHistoryEntry entry) {
    final statusColor = entry.completed
        ? Colors.green
        : Theme.of(context).colorScheme.tertiary;
    final title = _deriveTitle(entry);
    final subtitle = _buildHistorySubtitle(entry);

    return FilledContainer(
      margin: EdgeInsets.symmetric(horizontal: 8),
      padding: EdgeInsets.all(8),
      radius: 15,
      child: GestureDetector(
        onTap: () => _handleHistoryTap(context, entry),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, maxLines: 2, overflow: TextOverflow.ellipsis),
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.labelMedium,
                      ),
                      Text(
                        _formatTimestamp(entry.updatedAt),
                        style: Theme.of(context).textTheme.labelSmall,
                      ),
                    ],
                  ),
                ),
                Column(
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(Icons.circle, size: 10, color: statusColor),
                    DeleteConfirm(
                      delete: () => _confirmDeleteHistory(context, entry),
                    ),
                  ],
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  String _buildHistorySubtitle(AiChatHistoryEntry entry) {
    if (entry.origins.isNotEmpty) {
      return entry.origins.map((o) => o.recipient).toSet().join(' / ');
    }
    final serviceLabel = entry.serviceId;
    if (entry.model.isEmpty) {
      return serviceLabel;
    }
    return '$serviceLabel · ${entry.model}';
  }

  String _deriveTitle(AiChatHistoryEntry entry) {
    for (final message in entry.messages) {
      if (message is HumanChatMessage) {
        final content = message.contentAsString.trim();
        if (content.isNotEmpty) {
          final firstLine = content.split('\n').first.trim();
          return firstLine;
        }
      }
    }
    if (entry.messages.isNotEmpty) {
      return 'Conversation';
    }
    return 'Empty conversation';
  }

  String _formatTimestamp(int timestamp) {
    final dateTime = DateTime.fromMillisecondsSinceEpoch(timestamp).toLocal();
    String twoDigits(int value) => value.toString().padLeft(2, '0');
    final date =
        '${dateTime.year}-${twoDigits(dateTime.month)}-${twoDigits(dateTime.day)}';
    final time = '${twoDigits(dateTime.hour)}:${twoDigits(dateTime.minute)}';
    return '$date $time';
  }

  Future<void> _handleHistoryTap(
    BuildContext context,
    AiChatHistoryEntry entry,
  ) async {
    _abort();
    _authorizedTools = null;
    if (!mounted || !context.mounted) return;
    ref.read(aiChatProvider.notifier).loadHistoryEntry(entry);

    setState(() {
      _searchChoice = null;
    });

    Navigator.of(context).pop();
    _scrollToBottom();
  }

  Future<void> _confirmDeleteHistory(
    BuildContext context,
    AiChatHistoryEntry entry,
  ) async {
    if (ref.read(aiChatProvider.notifier).currentSessionId() == entry.id) {
      _cancelStreaming();
    }
    await ref.read(aiHistoryProvider.notifier).remove(entry.id);
  }

  Future<void> _confirmClearHistory(BuildContext context) async {
    _cancelStreaming();
    await ref.read(aiHistoryProvider.notifier).clear();
  }

  List<String> _chatTools(AiProvider provider) =>
      _authorizedTools?.provider == provider
      ? _authorizedTools!.tools
            .where(Prefs().availableAiToolIds.contains)
            .toList()
      : Prefs().approvedChatTools(provider);

  Future<void> _selectTools(
    AiProvider provider, {
    List<String> suggested = const [],
  }) async {
    bool current() =>
        mounted &&
        !_selection &&
        !_isStreaming &&
        ref.read(aiProvidersProvider.notifier).getSelectedProvider() ==
            provider &&
        provider.searchMode(_searchChoice) == SearchMode.off;
    final result = await showToolApproval(
      context,
      provider: provider,
      isCurrent: current,
      once: [..._chatTools(provider), ...suggested],
    );
    if (result == null || !current()) return;
    setState(
      () => _authorizedTools = result.once
          ? ChatDelivery(provider, selection: false, tools: result.ids)
          : null,
    );
  }

  void _sendMessage({bool isRegenerate = false}) {
    if (_isStreaming || inputController.text.trim().isEmpty) return;
    if (_selection &&
        !Prefs().aiPrivacy.permits(AiData.bookText, _selectionBookKey)) {
      AnxToast.show(L10n.of(context).privacyBlocked(AiData.bookText));
      return;
    }
    final plan = _preview;
    final current = ref
        .read(aiProvidersProvider.notifier)
        .getSelectedProvider();
    if (plan == null ||
        current != plan.provider ||
        plan.selection != _selection ||
        (_selection && plan.bookKey != _selectionBookKey) ||
        plan.mode != current!.searchMode(_searchChoice) ||
        (!plan.selection &&
            plan.mode == SearchMode.off &&
            !listEquals(plan.tools, _chatTools(current))) ||
        !plan.tools.every(Prefs().availableAiToolIds.contains)) {
      AnxToast.show(L10n.of(context).aiServiceNotConfigured);
      setState(() {});
      return;
    }
    final message = inputController.text;
    final prompt = _pendingPrompt;
    final generation = ++_generation;
    final chat = ref.read(aiChatProvider.notifier);
    _chat = chat;
    final stream = chat.sendMessageStream(
      message,
      ref,
      isRegenerate,
      delivery: plan,
      owner: this,
    );
    final session = chat.currentSessionId();
    inputController.clear();
    setState(() {
      _isStreaming = true;
      _pendingPrompt = null;
      _authorizedTools = null;
      _selection = false;
      _quotes.clear();
    });
    void done() {
      if (!mounted || generation != _generation) return;
      _messageSubscription = null;
      setState(() => _isStreaming = false);
    }

    _scrollToBottom();
    _messageSubscription = stream.listen(
      (_) {
        if (mounted && generation == _generation) _scrollToBottom(follow: true);
      },
      onError: (Object error) {
        if (!mounted || generation != _generation) return;
        if (chat.currentSessionId() == session) {
          if (inputController.text.isEmpty) {
            inputController.text = message;
            _selection = plan.selection;
            _selectionBookKey = plan.bookKey;
            _pendingPrompt = prompt;
            _quotes.addAll(plan.quotes);
          }
          AnxToast.show(
            error is SearchFailure
                ? webSearchError(L10n.of(context), error)
                : aiRequestError(L10n.of(context), error),
          );
        }
        done();
      },
      onDone: done,
      cancelOnError: true,
    );
  }

  void _draft(String text) {
    inputController.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    _inputFocus.requestFocus();
  }

  void _useQuickPrompt(ChatPrompt prompt) {
    var existing = inputController.text;
    final previous = _pendingPrompt?.prompt;
    if (previous != null && existing.startsWith(previous)) {
      existing = existing.substring(previous.length).trimLeft();
    }
    _draft(existing.isEmpty ? prompt.prompt : '${prompt.prompt} $existing');
    setState(() {
      _pendingPrompt = prompt;
      if (prompt.tools.isNotEmpty) _searchChoice = null;
    });
  }

  void _draftChanged(String text) {
    if (text.isEmpty ||
        (_pendingPrompt != null && !text.startsWith(_pendingPrompt!.prompt))) {
      setState(() {
        _pendingPrompt = null;
        if (text.isEmpty) {
          _selection = false;
          _quotes.clear();
        }
      });
    }
  }

  void _clearMessage() {
    _abort();
    ref.read(aiChatProvider.notifier).clear();
    setState(() {
      _authorizedTools = null;
      _searchChoice = null;
    });
  }

  void _regenerateLastMessage() {
    if (_isStreaming) return;
    final messages = ref.read(aiChatProvider).value;
    if (messages == null) return;
    final index = messages.lastIndexWhere(
      (message) => message is HumanChatMessage,
    );
    if (index < 0) return;
    final message = messages[index].contentAsString;
    final id = ref.read(aiChatProvider.notifier).currentSessionId();
    final origin = id == null
        ? null
        : ref
              .read(aiHistoryProvider.notifier)
              .findById(id)
              ?.origins
              .where((item) => item.index == index + 1)
              .firstOrNull;
    // Preserve the selection boundary for older history with no recorded scope.
    if (origin == null || !origin.scope.startsWith('input ·')) {
      attachSelection(message);
      if (origin != null) _quotes.addAll(origin.quotes);
      _inputFocus.requestFocus();
    } else {
      final draft = inputController.text;
      _draft(draft.isEmpty ? message : '$draft\n\n$message');
    }
  }

  void _copyMessageContent(String content) {
    final parsed = parseReasoningContent(content);
    final clipboardText = _buildCopyableText(parsed, content);
    Clipboard.setData(ClipboardData(text: clipboardText));
    AnxToast.show(L10n.of(context).notesPageCopied);
  }

  void _abort() {
    ++_generation;
    if (_isStreaming) _chat?.stop(owner: this);
    _messageSubscription?.cancel();
    _messageSubscription = null;
    _isStreaming = false;
  }

  void _cancelStreaming() {
    _abort();
    if (mounted) {
      setState(() {
        _authorizedTools = null;
        _searchChoice = null;
      });
    }
  }

  void _onMenu(_ChatMenu action, {String? setting}) {
    final l = L10n.of(context);
    switch (action) {
      case _ChatMenu.history:
        _scaffoldKey.currentState?.openDrawer();
      case _ChatMenu.newChat:
        _clearMessage();
      case _ChatMenu.settings:
        Navigator.push(
          context,
          MaterialPageRoute<void>(
            builder: (_) => Scaffold(
              appBar: AppBar(title: Text(l.settingsAi)),
              body: setting == null
                  ? const AISettings()
                  : SettingFocus(label: setting, child: const AISettings()),
            ),
          ),
        );
      case _ChatMenu.font:
        showDialog<void>(
          context: context,
          builder: (dialog) => StatefulBuilder(
            builder: (_, update) => AlertDialog(
              scrollable: true,
              title: Text(l.aiChatFontSize),
              content: SizedBox(
                width: 320,
                child: Row(
                  children: [
                    Text(_fontSize.round().toString()),
                    Expanded(
                      child: Slider(
                        value: _fontSize,
                        min: 10,
                        max: 24,
                        divisions: 14,
                        onChanged: (value) {
                          update(() => Prefs().aiChatFontSize = value);
                        },
                      ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialog),
                  child: Text(l.commonConfirm),
                ),
              ],
            ),
          ),
        );
    }
  }

  void _openReport() {
    final handle = ReaderScope.of(context);
    final player = handle?.player;
    if (handle == null || player == null) return;
    Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => EvidenceSheet(
          player.source,
          handle.bookId,
          player.returnToSource,
          bookKey: handle.privacyKey,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final providers = ref.watch(aiProvidersProvider);
    final drawer = ReaderDrawer(child: _buildHistoryDrawer(context));
    return ReaderComponentTheme.ensure(
      context,
      ListenableBuilder(
        listenable: Prefs(),
        builder: (context, _) => _buildChat(context, providers, drawer),
      ),
    );
  }

  Widget _buildChat(
    BuildContext context,
    List<AiProvider> allProviders,
    Widget drawer,
  ) {
    final l = L10n.of(context);
    final currentProvider = _currentProvider(allProviders);
    final mode = currentProvider?.searchMode(_searchChoice) ?? SearchMode.off;
    final canUseTools = mode == SearchMode.off && !_selection;
    final prefs = Prefs();
    final blocked =
        _selection &&
        !prefs.aiPrivacy.permits(AiData.bookText, _selectionBookKey);
    final reader = ReaderScope.of(context)?.player?.source;
    final plan =
        !blocked &&
            currentProvider?.canSend == true &&
            (!_selection || _quotes.isEmpty || reader != null)
        ? ChatDelivery(
            currentProvider!,
            mode: mode,
            selection: _selection,
            bookKey: _selection ? _selectionBookKey : null,
            reader: reader,
            quotes: _selection ? _quotes : const [],
            tools: canUseTools ? _chatTools(currentProvider) : const [],
          )
        : null;
    final missing = (_pendingPrompt?.tools ?? const <String>[])
        .where((id) => plan?.tools.contains(id) != true)
        .toList();
    final classified = missing
        .where(AiPrivacy.toolRequirements.containsKey)
        .toList();
    final permissions = classified.expand(prefs.aiPrivacy.toolBlocks).toSet();
    final disabled = missing
        .where((id) => !prefs.enabledAiToolIds.contains(id))
        .firstOrNull;
    _preview = missing.isEmpty ? plan : null;
    final prompts = chatPrompts(
      l,
      reading: widget.reading,
      selection: _selection,
      extra: widget.quickPromptChips,
    );
    final report = reader != null && widget.reading ? _openReport : null;

    void updateCurrent(AiProvider next) {
      if (!mounted || _isStreaming) return;
      final registry = ref.read(aiProvidersProvider.notifier);
      if (registry.getSelectedProvider() != currentProvider) return;
      final once = _authorizedTools;
      final sameModel = next.model == currentProvider?.model;
      if (!sameModel) _searchChoice = null;
      registry.updateProvider(next);
      // Changing effort must not undo an explicit "skip once".
      _authorizedTools =
          sameModel && once != null && once.provider == currentProvider
          ? ChatDelivery(
              registry.getSelectedProvider()!,
              selection: false,
              tools: once.tools,
            )
          : null;
    }

    Future<void> pickModel() async {
      if (currentProvider == null) return;
      final selected = await showModelPickerDialog(
        context: context,
        provider: currentProvider,
        currentModel: currentProvider.model,
        isCurrent: () =>
            mounted &&
            ref.read(aiProvidersProvider.notifier).getSelectedProvider() ==
                currentProvider,
      );
      if (selected != null && selected != currentProvider.model) {
        updateCurrent(currentProvider.chooseModel(selected));
      }
    }

    void configure() {
      openAiProviderSettings(
        context,
        providerId: currentProvider?.id,
        showApiKeys: currentProvider?.hasValidKey == false,
      );
    }

    String status() {
      if (blocked) return l.privacyBlocked(AiData.bookText);
      if (plan != null && missing.isNotEmpty) {
        if (permissions.isNotEmpty) {
          return l.toolBlockMessage(permissions);
        }
        final names = (disabled == null ? missing : [disabled])
            .map((id) => AiToolRegistry.displayNameForId(id, l10n: l))
            .join(l.chinese ? '、' : ', ');
        if (disabled != null) {
          return l.chinese ? '请先启用 $names' : 'Enable $names in settings';
        }
        return l.chinese ? '选择工具 · $names' : 'Choose tools · $names';
      }
      if (plan != null) {
        final tools = plan.tools.map(
          (id) => AiToolRegistry.displayNameForId(id, l10n: l),
        );
        final duration = _authorizedTools?.provider == plan.provider
            ? (l.chinese ? '仅本次' : 'Once')
            : (l.chinese ? '默认批准' : 'Default');
        final origin = Uri.parse(plan.provider.url.trim()).origin;
        final scope = l.chinese
            ? plan.scopeDescription
            : [
                if (tools.isNotEmpty)
                  'Selected tools can return data'
                else if (plan.selection)
                  'Input and selection only'
                else
                  'Input only',
                'No chat history',
                if (plan.mode != SearchMode.off) 'Web search',
              ].join(' · ');
        if (tools.isEmpty) return '$scope · $origin';
        final summary = tools.length <= 3
            ? tools.join(l.chinese ? '、' : ', ')
            : (l.chinese ? '${tools.length} 项工具' : '${tools.length} tools');
        return '$duration · $summary · $scope · $origin';
      }
      if (currentProvider == null) {
        return l.chinese ? '还没有启用 AI 服务' : 'Enable an AI provider to begin';
      }
      if (currentProvider.model.trim().isEmpty) {
        return l.settingsAiProviderSelectModel;
      }
      if (!currentProvider.hasValidKey) {
        return l.chinese
            ? '请为 ${currentProvider.title} 添加 API Key'
            : 'Add an API key for ${currentProvider.title}';
      }
      if (!currentProvider.canSend) {
        return l.chinese ? '请检查服务地址和密钥' : 'Check the endpoint and API key';
      }
      return l.chinese
          ? '选文来源已关闭，请重新选取原文'
          : 'Reopen the book and select the passage again';
    }

    VoidCallback? onStatus;
    if (blocked) {
      onStatus = () => openAiPrivacy(context, focus: AiData.bookText);
    } else if (plan != null && permissions.isNotEmpty) {
      onStatus = () => openAiPrivacy(context, tools: classified);
    } else if (currentProvider?.canSend != true) {
      onStatus = configure;
    } else if (disabled != null) {
      onStatus = () => _onMenu(
        _ChatMenu.settings,
        setting: AiToolRegistry.displayNameForId(disabled, l10n: l),
      );
    } else if (plan != null && canUseTools) {
      onStatus = () => _selectTools(plan.provider, suggested: missing);
    }

    final input = _ChatComposer(
      controller: inputController,
      focus: _inputFocus,
      streaming: _isStreaming,
      onChanged: _draftChanged,
      onSend: _preview == null ? null : _sendMessage,
      onStop: _cancelStreaming,
      status: status(),
      notice: _preview == null,
      onStatus: onStatus,
      canDictate: plan != null,
      prompts: prompts,
      onPrompt: _useQuickPrompt,
      onReport: report,
      onDismissTask: _isStreaming || plan == null || missing.isEmpty
          ? null
          : () => setState(() {
              _pendingPrompt = null;
              _authorizedTools = ChatDelivery(plan.provider, selection: false);
            }),
      tools: canUseTools && plan != null
          ? IconButton(
              key: const ValueKey('chat-tools'),
              tooltip: l.chinese ? '工具授权' : 'Tool permissions',
              icon: Icon(
                plan.tools.isEmpty ? Icons.build_outlined : Icons.build,
                size: 19,
              ),
              isSelected: plan.tools.isNotEmpty,
              onPressed: _isStreaming
                  ? null
                  : () => _selectTools(plan.provider, suggested: missing),
            )
          : null,
      search: currentProvider == null
          ? null
          : WebSearchButton(
              provider: currentProvider,
              useModelEffort: true,
              enabled: !_isStreaming,
              choice: _searchChoice,
              onChanged: (choice) => setState(() {
                _searchChoice = choice;
                _authorizedTools = null;
                if (choice != null) _pendingPrompt = null;
              }),
              switchModel: (model) =>
                  updateCurrent(currentProvider.chooseModel(model)),
            ),
      effort: currentProvider == null || currentProvider.levels.isEmpty
          ? null
          : ThinkingControl(
              custom: isCustomAiProfile(currentProvider.id),
              model: currentProvider.model,
              levels: currentProvider.levels,
              selected: currentProvider.effort,
              onChanged: _isStreaming
                  ? null
                  : (level) =>
                        updateCurrent(currentProvider.chooseEffort(level)),
            ),
    );
    final trailing = widget.trailing ?? const <Widget>[];
    final consent =
        EnvVar.isAppStore && prefs.shouldShowHint(HintKey.aiDataSharingConsent);
    final s = ui.AnxTheme.of(context);
    // Keep Material descendants (Markdown, selection and action labels) on
    // the same readable foreground as the Anx sheet, including in ink mode.
    final base = Theme.of(context);
    final chatTheme = base.copyWith(
      brightness: s.dark ? Brightness.dark : Brightness.light,
      colorScheme: base.colorScheme.copyWith(
        brightness: s.dark ? Brightness.dark : Brightness.light,
        primary: s.accent,
        onPrimary: s.onAccent,
        surface: s.panel,
        surfaceContainerLowest: s.panel,
        surfaceContainerLow: s.tint(.025),
        surfaceContainer: s.tint(.04),
        surfaceContainerHigh: s.wash,
        surfaceContainerHighest: s.wash,
        primaryContainer: s.tint(.10),
        onPrimaryContainer: s.text,
        onSurface: s.text,
        onSurfaceVariant: s.secondary,
        outline: s.line,
      ),
      textTheme: base.textTheme.apply(bodyColor: s.text, displayColor: s.text),
      iconTheme: base.iconTheme.copyWith(color: s.text),
    );
    return Theme(
      data: chatTheme,
      child: LayoutBuilder(
        builder: (context, pane) => Scaffold(
          key: _scaffoldKey,
          backgroundColor: widget.onSheet ? Colors.transparent : s.canvas,
          drawer: drawer,
          appBar: _ChatHeader(
            provider: currentProvider,
            busy: _isStreaming || consent,
            compact:
                pane.maxWidth < 320 + trailing.length * 48 ||
                pane.maxHeight < 330,
            trailing: trailing,
            onMenu: _onMenu,
            onConnection: () => _showChatConnection(
              context,
              providers: allProviders,
              current: currentProvider,
              select: _onProviderSelected,
              pickModel: pickModel,
            ),
          ),
          body: consent
              ? _buildDataSharingConsent(context)
              : Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 860),
                    child: LayoutBuilder(
                      builder: (context, area) => Column(
                        children: [
                          Expanded(
                            child: _ChatMessages(
                              controller: _scrollController,
                              streaming: _isStreaming,
                              empty: () => _ChatTasks(
                                prompts: prompts,
                                onPrompt: _useQuickPrompt,
                                reading: widget.reading,
                                selection: _selection,
                                onReport: report,
                              ),
                              item: (message, index, streaming, last) =>
                                  _buildMessageItem(
                                    message,
                                    index,
                                    streaming,
                                    last,
                                    s,
                                  ),
                            ),
                          ),
                          ConstrainedBox(
                            constraints: BoxConstraints(
                              maxHeight: area.maxHeight < 270
                                  ? area.maxHeight * .8
                                  : (area.maxHeight * .7).clamp(185.0, 320.0),
                            ),
                            child: input,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
        ),
      ),
    );
  }

  Widget _buildDataSharingConsent(BuildContext context) {
    final theme = Theme.of(context);
    final maxWidth = MediaQuery.of(context).size.width * 0.9;
    final constrainedWidth = maxWidth > 500 ? 500.0 : maxWidth;

    return Container(
      color: theme.colorScheme.surface,
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: constrainedWidth),
            child: FilledContainer(
              padding: const EdgeInsets.all(24),
              radius: 20,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.privacy_tip_outlined,
                    size: 56,
                    color: theme.colorScheme.primary,
                  ),
                  const SizedBox(height: 20),
                  Text(
                    L10n.of(context).aiDataSharingTitle,
                    style: theme.textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 16),
                  Text(
                    L10n.of(context).aiDataSharingContent,
                    style: theme.textTheme.bodyMedium,
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 24),
                  AnxButton(
                    onPressed: () {
                      Prefs().setShowHint(HintKey.aiDataSharingConsent, false);
                      setState(() {});
                    },
                    child: Text(L10n.of(context).aiDataSharingAgree),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildMessageItem(
    ChatMessage message,
    int index,
    bool isStreaming,
    ChatMessage? lastAssistantMessage,
    ui.AnxTheme s,
  ) {
    final isUser = message is HumanChatMessage;
    final id = ref.read(aiChatProvider.notifier).currentSessionId();
    final origin = id == null || isUser || isStreaming
        ? null
        : ref
              .read(aiHistoryProvider.notifier)
              .findById(id)
              ?.origins
              .where((e) => e.index == index)
              .firstOrNull;
    final content = chatMessageDisplayContent(message);
    final parsed = message is WebChatMessage
        ? null
        : parseReasoningContent(content);
    final isLongMessage = content.length > 300;

    return Padding(
      padding: EdgeInsets.only(
        bottom: 8.0,
        left: isUser ? 8.0 : 0,
        right: isUser ? 0 : 8.0,
      ),
      child: Row(
        mainAxisAlignment: isUser
            ? MainAxisAlignment.end
            : MainAxisAlignment.start,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(width: 8),
          Flexible(
            child: Container(
              key: ValueKey('aiChatBubble-$index'),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: chatCardColor(s, isUser: isUser),
                border: Border.all(color: s.line),
                borderRadius: s.corners(18),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (origin != null) ...[
                    Text(
                      origin.recipient,
                      style: Theme.of(context).textTheme.labelSmall,
                    ),
                    for (final quote in origin.quotes)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.format_quote),
                        title: Text(
                          quote.text,
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text('${quote.label} · 回到原文'),
                        onTap: () async {
                          final ok = await ReaderScope.of(context)?.player
                              ?.returnToSource(quote);
                          if (ok != true) {
                            AnxToast.show('请先打开对应版本的原书，未跳转');
                            return;
                          }
                          if (mounted && ModalRoute.of(context) is PopupRoute) {
                            Navigator.pop(context);
                          }
                        },
                      ),
                    if (origin.quotes.isNotEmpty && parsed != null)
                      ReportExports(
                        EvidenceReport(
                          version: origin.quotes.first.version,
                          scope: 'selection',
                          order: origin.quotes
                              .map((q) => q.index)
                              .toSet()
                              .toList(),
                          recipient: origin.recipient,
                          created: ref
                              .read(aiHistoryProvider.notifier)
                              .findById(id!)!
                              .updatedAt,
                          ledger: [
                            for (final q in origin.quotes)
                              Coverage(
                                q.index,
                                q.start,
                                q.end,
                                q.total,
                                null,
                                page: q.page,
                              ),
                          ],
                          items: [
                            for (final q in origin.quotes)
                              Evidence(
                                EvidenceKind.inference,
                                splitReasoningEnvelope(content).answerContent,
                                q,
                              ),
                          ],
                        ),
                      ),
                  ],
                  if (message is WebChatMessage)
                    WebAnswerView(message.answer, fontSize: _fontSize)
                  else
                    isUser
                        ? _buildCollapsibleText(content, isLongMessage)
                        : _buildAssistantTimeline(parsed!, isStreaming),
                  if (!isUser && !isStreaming)
                    Wrap(
                      alignment: WrapAlignment.end,
                      children: [
                        if (identical(message, lastAssistantMessage))
                          TextButton(
                            onPressed: _regenerateLastMessage,
                            child: Text(L10n.of(context).aiRegenerate),
                          ),
                        TextButton(
                          onPressed: () {
                            if (message is WebChatMessage) {
                              Clipboard.setData(ClipboardData(text: content));
                              AnxToast.show(L10n.of(context).notesPageCopied);
                            } else {
                              _copyMessageContent(content);
                            }
                          },
                          child: Text(L10n.of(context).commonCopy),
                        ),
                      ],
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 8),
        ],
      ),
    );
  }

  String _buildCopyableText(ParsedReasoning parsed, String fallback) {
    final buffer = StringBuffer();
    var hasWrittenSection = false;

    void startSection() {
      if (hasWrittenSection) {
        buffer.writeln();
      } else {
        hasWrittenSection = true;
      }
    }

    // void appendField(String label, String? value) {
    //   final trimmed = value?.trim();
    //   if (trimmed != null && trimmed.isNotEmpty) {
    //     buffer.writeln('$label: $trimmed');
    //   }
    // }

    for (final entry in parsed.timeline) {
      switch (entry.type) {
        case ParsedReasoningEntryType.reply:
          final text = entry.text?.trim();
          if (text != null && text.isNotEmpty) {
            startSection();
            buffer.writeln(text);
          }
          break;
        case ParsedReasoningEntryType.tool:
          // final step = entry.toolStep;
          // if (step != null) {
          //   startSection();
          //   buffer.writeln('[${step.name} (${step.status})]');
          //   appendField('Input', step.input);
          //   appendField('Output', step.output);
          //   appendField('Error', step.error);
          // }
          break;
      }
    }

    final copyText = buffer.toString().trimRight();
    if (copyText.isEmpty) {
      return fallback;
    }
    return copyText;
  }

  Widget _buildAssistantTimeline(ParsedReasoning parsed, bool isStreaming) {
    if (parsed.timeline.isEmpty) {
      return isStreaming ? const ReaderSkeleton() : const SizedBox.shrink();
    }

    final reasoningWidgets = _buildTimelineWidgets(
      parsed.reasoningTimeline,
      fontSize: (_fontSize - 1).clamp(10.0, _fontSize).toDouble(),
    );
    final answerWidgets = _buildTimelineWidgets(
      parsed.answerTimeline,
      fontSize: _fontSize,
    );
    final widgets = <Widget>[];

    if (reasoningWidgets.isNotEmpty) {
      widgets.add(_buildThinkingPanel(reasoningWidgets));
    }
    if (answerWidgets.isNotEmpty) {
      if (widgets.isNotEmpty) {
        widgets.add(const SizedBox(height: 8));
      }
      widgets.addAll(answerWidgets);
    } else if (widgets.isEmpty && isStreaming) {
      widgets.add(const ReaderSkeleton());
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: widgets,
    );
  }

  List<Widget> _buildTimelineWidgets(
    List<ParsedReasoningEntry> timeline, {
    required double fontSize,
  }) {
    final widgets = <Widget>[];
    for (var i = 0; i < timeline.length; i++) {
      final entry = timeline[i];
      switch (entry.type) {
        case ParsedReasoningEntryType.reply:
          if (entry.text != null && entry.text!.trim().isNotEmpty) {
            widgets.add(
              StyledMarkdown(
                data: entry.text!,
                selectable: true,
                fontSize: fontSize,
              ),
            );
          }
          break;
        case ParsedReasoningEntryType.tool:
          if (entry.toolStep != null) {
            widgets.add(_buildToolTile(entry.toolStep!));
          }
          break;
      }

      if (i != timeline.length - 1) {
        widgets.add(const SizedBox(height: 8));
      }
    }
    return widgets;
  }

  Widget _buildThinkingPanel(List<Widget> children) {
    final theme = Theme.of(context);
    final accentColor = theme.colorScheme.secondary.withValues(alpha: 0.82);
    final subtleColor = theme.colorScheme.secondary.withValues(alpha: 0.68);
    return Theme(
      data: theme.copyWith(dividerColor: Colors.transparent),
      child: ExpansionTile(
        initiallyExpanded: false,
        dense: true,
        visualDensity: VisualDensity.compact,
        tilePadding: EdgeInsets.zero,
        childrenPadding: const EdgeInsets.fromLTRB(28, 2, 0, 8),
        shape: const Border(),
        collapsedShape: const Border(),
        iconColor: subtleColor,
        collapsedIconColor: subtleColor,
        leading: Icon(
          Icons.psychology_alt_outlined,
          size: 15,
          color: accentColor,
        ),
        title: Text(
          L10n.of(context).aiThinkingHint,
          style: theme.textTheme.bodySmall?.copyWith(
            color: accentColor,
            fontSize: 12,
          ),
        ),
        children: [
          Container(
            margin: const EdgeInsets.only(left: 7),
            padding: const EdgeInsets.only(left: 12),
            decoration: BoxDecoration(
              border: Border(
                left: BorderSide(
                  color: subtleColor.withValues(alpha: 0.55),
                  width: 1,
                ),
              ),
            ),
            child: Opacity(
              opacity: 0.9,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: children,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildToolTile(ParsedToolStep step) {
    if (step.name == 'bookshelf_organize') {
      return OrganizeBookshelfStepTile(step: step);
    }
    if (step.name == 'mindmap_draw') {
      return MindmapStepTile(step: step);
    }
    if (step.name == 'apply_book_tags') {
      return ApplyBookTagsStepTile(step: step);
    }
    return ToolStepTile(step: step);
  }

  Widget _buildCollapsibleText(String text, bool isLongMessage) {
    if (!isLongMessage) {
      return SelectableText(
        text,
        style: TextStyle(fontSize: _fontSize),
        selectionControls: MaterialTextSelectionControls(),
      );
    }

    return _CollapsibleText(text: text, fontSize: _fontSize);
  }
}

class _CollapsibleText extends StatefulWidget {
  const _CollapsibleText({required this.text, this.fontSize = 14.0});

  final String text;
  final double fontSize;

  @override
  State<_CollapsibleText> createState() => _CollapsibleTextState();
}

class _CollapsibleTextState extends State<_CollapsibleText> {
  bool _isExpanded = false;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_isExpanded)
          SelectableText(
            widget.text,
            style: TextStyle(fontSize: widget.fontSize),
            selectionControls: MaterialTextSelectionControls(),
          )
        else
          Stack(
            children: [
              SelectableText(
                widget.text.substring(0, 300),
                style: TextStyle(fontSize: widget.fontSize),
                selectionControls: MaterialTextSelectionControls(),
              ),
              Positioned(
                bottom: 0,
                left: 0,
                right: 0,
                child: Container(
                  height: 40,
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Theme.of(context).colorScheme.surfaceContainer
                            .withValues(alpha: 0),
                        Theme.of(context).colorScheme.surfaceContainer,
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        TextButton(
          onPressed: () {
            setState(() {
              _isExpanded = !_isExpanded;
            });
          },
          child: Text(
            _isExpanded
                ? L10n.of(context).aiHintCollapse
                : L10n.of(context).aiHintExpand,
          ),
        ),
      ],
    );
  }
}
