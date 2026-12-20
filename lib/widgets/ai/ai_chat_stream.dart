import 'package:anx_reader/widgets/ai/request_error.dart';

import 'dart:async';

import 'package:anx_reader/service/reading/evidence_report.dart';
import 'package:anx_reader/widgets/reading_page/evidence_sheet.dart';
import 'package:anx_reader/page/reader_handle.dart';
import 'package:anx_reader/service/reading/reading_session.dart';
import 'package:anx_reader/service/ai/model_gateway.dart';
import 'package:anx_reader/widgets/ai/provider_picker.dart';
import 'package:anx_reader/service/ai/model_reasoning.dart';
import 'package:anx_reader/widgets/ai/thinking.dart';
import 'package:anx_reader/widgets/ai/tool_approval.dart';
import 'package:flutter/foundation.dart' show listEquals;

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/enums/hint_key.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/models/ai_provider.dart';
import 'package:anx_reader/widgets/voice/recording.dart';
import 'package:anx_reader/providers/ai_chat.dart';
import 'package:anx_reader/providers/ai_history.dart';
import 'package:anx_reader/providers/ai_providers.dart';
import 'package:anx_reader/service/ai/tools/ai_tool_registry.dart';
import 'package:anx_reader/service/ai/ai_history.dart';
import 'package:anx_reader/service/ai/hosted_search.dart';
import 'package:anx_reader/service/ai/web_answer.dart';
import 'package:anx_reader/widgets/ai/web_search.dart';
import 'package:anx_reader/utils/env_var.dart';
import 'package:anx_reader/utils/toast/common.dart';
import 'package:anx_reader/utils/ai_reasoning_parser.dart';
import 'package:anx_reader/widgets/ai/model_picker_dialog.dart';
import 'package:anx_reader/widgets/ai/tool_step_tile.dart';
import 'package:anx_reader/widgets/ai/tool_tiles/apply_book_tags_step_tile.dart';
import 'package:anx_reader/widgets/ai/tool_tiles/mindmap_step_tile.dart';
import 'package:anx_reader/widgets/ai/tool_tiles/organize_bookshelf_step_tile.dart';
import 'package:anx_reader/widgets/common/anx_button.dart';
import 'package:anx_reader/widgets/common/container/filled_container.dart';
import 'package:anx_reader/widgets/delete_confirm.dart';
import 'package:anx_reader/widgets/markdown/styled_markdown.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:skeletonizer/skeletonizer.dart';
import 'package:langchain_core/chat_models.dart';

import 'package:anx_reader/models/ai_quick_prompt_chip.dart';

part 'chat_messages.dart';

class AiChatStream extends ConsumerStatefulWidget {
  const AiChatStream({
    super.key,
    this.initialMessage,
    this.initialQuote,
    this.quickPromptChips = const [],
    this.trailing,
  });

  final String? initialMessage;
  final SourceRange? initialQuote;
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
  ChatDelivery? _preview;
  ChatDelivery? _authorizedTools;
  AiChat? _chat;
  final _quotes = <SourceRange>[];
  void attachSelection(String text, {SourceRange? quote}) {
    if (text.trim().isEmpty) return;
    if (quote != null) _quotes.add(quote);
    final draft = inputController.text;
    inputController.text = draft.isEmpty ? text : '$draft\n\n$text';
    inputController.selection = TextSelection.collapsed(
      offset: inputController.text.length,
    );
    setState(() {
      _selection = true;
      _authorizedTools = null;
      _searchChoice = null;
    });
  }

  StreamSubscription<List<ChatMessage>>? _messageSubscription;
  final ScrollController _scrollController = ScrollController();
  bool _isStreaming = false;
  SearchChoice? _searchChoice;
  late List<String> _suggestedPrompts;
  late List<String> _starterPrompts;
  double _fontSize = 14.0;

  List<Map<String, String>> _getQuickPrompts(BuildContext context) {
    return [
      {
        'label': L10n.of(context).aiQuickPromptExplain,
        'prompt': L10n.of(context).aiQuickPromptExplainText,
      },
      {
        'label': L10n.of(context).aiQuickPromptOpinion,
        'prompt': L10n.of(context).aiQuickPromptOpinionText,
      },
      {
        'label': L10n.of(context).aiQuickPromptSummary,
        'prompt': L10n.of(context).aiQuickPromptSummaryText,
      },
      {
        'label': L10n.of(context).aiQuickPromptAnalyze,
        'prompt': L10n.of(context).aiQuickPromptAnalyzeText,
      },
      {
        'label': L10n.of(context).aiQuickPromptSuggest,
        'prompt': L10n.of(context).aiQuickPromptSuggestText,
      },
    ];
  }

  @override
  void initState() {
    super.initState();
    _fontSize = Prefs().aiChatFontSize;
    if (widget.initialQuote case final q?) _quotes.add(q);
    inputController.text = widget.initialMessage ?? '';
    _selection = inputController.text.isNotEmpty;
    _scrollToBottom();
  }

  Locale? _promptLocale;
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final locale = Localizations.localeOf(context);
    if (_promptLocale == locale) return;
    _promptLocale = locale;
    final l = L10n.of(context);
    _starterPrompts = [
      l.quickPrompt1,
      l.quickPrompt2,
      l.quickPrompt3,
      l.quickPrompt4,
      l.quickPrompt5,
      l.quickPrompt6,
      l.quickPrompt7,
      l.quickPrompt8,
      l.quickPrompt9,
      l.quickPrompt10,
      l.quickPrompt11,
      l.quickPrompt12,
    ];
    _suggestedPrompts = _pickSuggestedPrompts();
  }

  @override
  void dispose() {
    _abort();
    inputController.dispose();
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

  List<String> _pickSuggestedPrompts() {
    final prompts = List<String>.from(_starterPrompts)..shuffle();
    return prompts.take(3).toList(growable: false);
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients) {
        _scrollController.animateTo(
          _scrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeOut,
        );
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
      : Prefs().approvedChatTools(provider);

  Future<void> _selectTools(AiProvider provider) async {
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
      once: _authorizedTools?.provider == provider
          ? _authorizedTools!.tools
          : null,
    );
    if (result == null || !current()) return;
    setState(
      () => _authorizedTools = result.once
          ? ChatDelivery(provider, tools: result.ids)
          : null,
    );
  }

  void _sendMessage({bool isRegenerate = false}) {
    if (_isStreaming || inputController.text.trim().isEmpty) return;
    final plan = _preview;
    final current = ref
        .read(aiProvidersProvider.notifier)
        .getSelectedProvider();
    if (plan == null ||
        current != plan.provider ||
        plan.selection != _selection ||
        plan.mode != current!.searchMode(_searchChoice) ||
        (!plan.selection &&
            plan.mode == SearchMode.off &&
            !listEquals(plan.tools, _chatTools(current))) ||
        !plan.tools.every(Prefs().enabledAiToolIds.contains)) {
      AnxToast.show(L10n.of(context).aiServiceNotConfigured);
      setState(() {});
      return;
    }
    final message = inputController.text;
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
      _authorizedTools = null;
      _selection = false;
      _quotes.clear();
    });
    void done() {
      if (!mounted || generation != _generation) return;
      _messageSubscription = null;
      setState(() => _isStreaming = false);
    }

    _messageSubscription = stream.listen(
      (_) {
        if (mounted && generation == _generation) _scrollToBottom();
      },
      onError: (Object error) {
        if (!mounted || generation != _generation) return;
        if (chat.currentSessionId() == session) {
          if (inputController.text.isEmpty) {
            inputController.text = message;
            _selection = plan.selection;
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

  void _useQuickPrompt(String prompt) {
    final existing = inputController.text;
    inputController.text = existing.isEmpty ? prompt : '$prompt $existing';
    inputController.selection = TextSelection.collapsed(
      offset: inputController.text.length,
    );
  }

  void _clearMessage() {
    _abort();
    ref.read(aiChatProvider.notifier).clear();
    setState(() {
      _authorizedTools = null;
      _searchChoice = null;
      _suggestedPrompts = _pickSuggestedPrompts();
    });
  }

  void _regenerateLastMessage() {
    if (_isStreaming) return;
    final messages = ref.read(aiChatProvider).value;
    if (messages == null) return;
    for (final message in messages.reversed.whereType<HumanChatMessage>()) {
      // Re-send only after reviewing the draft and its current destination.
      attachSelection(message.contentAsString);
      return;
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

  void _showFontSizeMenu(BuildContext context) {
    final renderBox = context.findRenderObject() as RenderBox?;
    final offset = renderBox?.localToGlobal(Offset.zero) ?? Offset.zero;
    final size = renderBox?.size ?? Size.zero;

    showMenu(
      context: context,
      position: RelativeRect.fromLTRB(
        offset.dx,
        offset.dy + size.height,
        offset.dx + size.width,
        offset.dy + size.height + 1,
      ),
      items: [
        PopupMenuItem(
          enabled: false,
          padding: EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: StatefulBuilder(
            builder: (context, setMenuState) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    L10n.of(context).aiChatFontSize,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  Row(
                    children: [
                      Text(
                        '${_fontSize.round()}',
                        style: Theme.of(context).textTheme.bodyMedium,
                      ),
                      Expanded(
                        child: Slider(
                          value: _fontSize,
                          min: 10.0,
                          max: 24.0,
                          divisions: 14,
                          onChanged: (value) {
                            setMenuState(() {});
                            setState(() {
                              _fontSize = value;
                            });
                            Prefs().aiChatFontSize = value;
                          },
                        ),
                      ),
                    ],
                  ),
                ],
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildComposer(BuildContext context, List<AiProvider> allProviders) {
    final quickPrompts = _getQuickPrompts(context);
    final currentProvider = _currentProvider(allProviders);

    final mode = currentProvider?.searchMode(_searchChoice) ?? SearchMode.off;
    final canUseTools = mode == SearchMode.off && !_selection;
    final reader = ReaderScope.of(context)?.player?.source;
    final plan = _preview =
        currentProvider?.canSend == true &&
            (!_selection || _quotes.isEmpty || reader != null)
        ? ChatDelivery(
            currentProvider!,
            mode: mode,
            selection: _selection,
            reader: reader,
            quotes: _selection ? _quotes : const [],
            tools: canUseTools ? _chatTools(currentProvider) : const [],
          )
        : null;
    final aiService = AiProviderPicker(
      providers: allProviders,
      selected: currentProvider,
      onSelected: _isStreaming ? null : _onProviderSelected,
    );
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final l = L10n.of(context);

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
          ? ChatDelivery(registry.getSelectedProvider()!, tools: once.tools)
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
      if (plan != null) {
        final tools = plan.tools.map(
          (id) => AiToolRegistry.displayNameForId(id, l10n: l),
        );
        final duration = _authorizedTools?.provider == plan.provider
            ? (l.chinese ? '仅本次' : 'Once')
            : (l.chinese ? '默认批准' : 'Default');
        final origin = Uri.parse(plan.provider.url.trim()).origin;
        if (tools.isEmpty) return '$origin · ${plan.scopeDescription}';
        final summary = tools.length <= 3
            ? tools.join('、')
            : (l.chinese ? '${tools.length} 项工具' : '${tools.length} tools');
        return '$origin · ${plan.scopeDescription} · $duration · $summary';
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

    final setup = currentProvider?.canSend != true;
    final statusColor = plan == null ? colors.error : colors.onSurfaceVariant;
    final controls = Wrap(
      spacing: 6,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (currentProvider != null) ...[
          WebSearchButton(
            provider: currentProvider,
            useModelEffort: true,
            enabled: !_isStreaming,
            choice: _searchChoice,
            onChanged: (choice) => setState(() {
              _searchChoice = choice;
              _authorizedTools = null;
            }),
            switchModel: (model) =>
                updateCurrent(currentProvider.chooseModel(model)),
          ),
          if (currentProvider.levels.isNotEmpty)
            ThinkingControl(
              custom: isCustomAiProfile(currentProvider.id),
              model: currentProvider.model,
              levels: currentProvider.levels,
              selected: currentProvider.effort,
              onChanged: _isStreaming
                  ? null
                  : (level) =>
                        updateCurrent(currentProvider.chooseEffort(level)),
            ),
        ],
      ],
    );
    final actions = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (canUseTools && plan != null)
          IconButton(
            key: const ValueKey('chat-tools'),
            tooltip: l.chinese ? '工具授权' : 'Tool permissions',
            icon: Icon(
              plan.tools.isEmpty ? Icons.build_outlined : Icons.build,
              size: 19,
            ),
            isSelected: plan.tools.isNotEmpty,
            onPressed: _isStreaming ? null : () => _selectTools(plan.provider),
          ),
        if (plan != null && !_isStreaming)
          DictationButton(controller: inputController),
        IconButton.filled(
          tooltip: _isStreaming
              ? (l.chinese ? '停止生成' : 'Stop')
              : (l.chinese ? '发送' : 'Send'),
          icon: Icon(_isStreaming ? Icons.stop : Icons.send, size: 19),
          onPressed: _isStreaming
              ? _cancelStreaming
              : plan == null
              ? null
              : _sendMessage,
        ),
      ],
    );
    return SafeArea(
      top: false,
      minimum: const EdgeInsets.fromLTRB(10, 4, 10, 10),
      child: Material(
        color: colors.surfaceContainerLowest,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(color: colors.outlineVariant),
        ),
        elevation: 2,
        shadowColor: colors.shadow.withValues(alpha: .14),
        clipBehavior: Clip.antiAlias,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(child: aiService),
                  if (currentProvider != null)
                    IconButton(
                      tooltip: l.settingsAiProviderSelectModel,
                      onPressed: _isStreaming ? null : pickModel,
                      icon: const Icon(Icons.tune_rounded, size: 19),
                    ),
                  PopupMenuButton<String>(
                    tooltip: l.tryAQuickPrompt,
                    icon: const Icon(Icons.bolt_rounded, size: 21),
                    onSelected: _useQuickPrompt,
                    itemBuilder: (_) => [
                      for (final prompt in quickPrompts)
                        PopupMenuItem(
                          value: prompt['prompt'],
                          child: Text(prompt['label']!),
                        ),
                    ],
                  ),
                ],
              ),
              Material(
                color: plan == null
                    ? colors.errorContainer.withValues(alpha: .35)
                    : colors.surfaceContainerLow,
                borderRadius: BorderRadius.circular(12),
                child: InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: _isStreaming
                      ? null
                      : setup
                      ? configure
                      : canUseTools && plan != null
                      ? () => _selectTools(plan.provider)
                      : null,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                    child: Row(
                      children: [
                        Icon(
                          plan == null
                              ? Icons.info_outline_rounded
                              : Icons.shield_outlined,
                          size: 16,
                          color: statusColor,
                        ),
                        const SizedBox(width: 7),
                        Expanded(
                          child: Text(
                            status(),
                            key: const ValueKey('chat-recipient'),
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: statusColor,
                            ),
                          ),
                        ),
                        if (setup) ...[
                          const SizedBox(width: 6),
                          Text(
                            l.chinese ? '去配置' : 'Set up',
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: colors.primary,
                            ),
                          ),
                          Icon(
                            Icons.chevron_right_rounded,
                            color: colors.primary,
                            size: 18,
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
              TextField(
                controller: inputController,
                onChanged: (text) {
                  if (text.isEmpty && _selection) {
                    setState(() {
                      _selection = false;
                      _quotes.clear();
                    });
                  }
                },
                decoration: InputDecoration(
                  contentPadding: const EdgeInsets.symmetric(
                    vertical: 14,
                    horizontal: 4,
                  ),
                  filled: false,
                  hintText: l.aiHintInputPlaceholder,
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                ),
                maxLines: 5,
                minLines: 1,
                textInputAction: TextInputAction.send,
                onSubmitted: (_) => _sendMessage(),
              ),
              LayoutBuilder(
                builder: (context, box) {
                  if (box.maxWidth < 420 && currentProvider != null) {
                    return Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      runSpacing: 4,
                      children: [
                        controls,
                        Align(
                          alignment: AlignmentDirectional.centerEnd,
                          child: actions,
                        ),
                      ],
                    );
                  }
                  return Row(
                    children: [
                      Expanded(child: controls),
                      actions,
                    ],
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final providers = ref.watch(aiProvidersProvider);
    final inputBox = ListenableBuilder(
      listenable: Prefs(),
      builder: (context, _) => _buildComposer(context, providers),
    );
    Widget buildEmptyState() {
      final theme = Theme.of(context);

      Widget buildQuickChipColumn() {
        if (widget.quickPromptChips.isEmpty) {
          return const SizedBox.shrink();
        }

        final chips = <Widget>[];
        for (var i = 0; i < widget.quickPromptChips.length; i++) {
          final chip = widget.quickPromptChips[i];
          chips.add(
            Padding(
              padding: EdgeInsets.only(top: i == 0 ? 0 : 8.0),
              child: GestureDetector(
                onLongPress: () => _useQuickPrompt(chip.prompt),
                child: ActionChip(
                  avatar: Icon(chip.icon, size: 18),
                  label: Text(chip.label),
                  onPressed: () => _useQuickPrompt(chip.prompt),
                ),
              ),
            ),
          );
        }

        return Positioned(
          right: 16,
          bottom: 16,
          child: SizedBox(
            height: MediaQuery.of(context).size.height * 0.3,
            child: SingleChildScrollView(
              // scrollDirection: Axis.horizontal,
              child: Column(mainAxisSize: MainAxisSize.min, children: chips),
            ),
          ),
        );
      }

      return Stack(
        children: [
          if (widget.quickPromptChips.isEmpty)
            Center(
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      L10n.of(context).tryAQuickPrompt,
                      style: theme.textTheme.titleMedium,
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      alignment: WrapAlignment.center,
                      spacing: 8,
                      runSpacing: 8,
                      children: _suggestedPrompts
                          .map(
                            (prompt) => GestureDetector(
                              onLongPress: () => _useQuickPrompt(prompt),
                              child: ActionChip(
                                label: Text(prompt),
                                onPressed: () => _useQuickPrompt(prompt),
                              ),
                            ),
                          )
                          .toList(growable: false),
                    ),
                  ],
                ),
              ),
            ),
          buildQuickChipColumn(),
        ],
      );
    }

    return Scaffold(
      key: _scaffoldKey,
      backgroundColor: Colors.transparent,
      appBar: AppBar(
        title: Text(L10n.of(context).aiChat),
        leading: IconButton(
          icon: const Icon(Icons.insert_drive_file),
          tooltip: L10n.of(context).history,
          onPressed: () => _scaffoldKey.currentState?.openDrawer(),
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.edit_document),
            onPressed: _clearMessage,
          ),
          Builder(
            builder: (context) => IconButton(
              icon: const Icon(Icons.more_vert),
              onPressed: () => _showFontSizeMenu(context),
            ),
          ),
          if (widget.trailing != null) ...widget.trailing!,
        ],
      ),
      drawer: Drawer(child: _buildHistoryDrawer(context)),
      body:
          EnvVar.isAppStore &&
              Prefs().shouldShowHint(HintKey.aiDataSharingConsent)
          ? _buildDataSharingConsent(context)
          : LayoutBuilder(
              builder: (context, constraints) => Column(
                children: [
                  Expanded(
                    child: _ChatMessages(
                      controller: _scrollController,
                      streaming: _isStreaming,
                      empty: buildEmptyState,
                      item: _buildMessageItem,
                    ),
                  ),
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight: constraints.maxHeight * .8,
                    ),
                    child: inputBox,
                  ),
                ],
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
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: isUser
                    ? Theme.of(context).colorScheme.surfaceContainer
                    : Theme.of(context).colorScheme.surface,
                borderRadius: BorderRadius.only(
                  topLeft: isUser ? const Radius.circular(12) : Radius.zero,
                  topRight: isUser ? Radius.zero : const Radius.circular(12),
                  bottomLeft: isUser ? Radius.zero : const Radius.circular(12),
                  bottomRight: isUser ? const Radius.circular(12) : Radius.zero,
                ),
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
                  if (!isUser)
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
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
      return isStreaming
          ? Skeletonizer.zone(child: Bone.multiText())
          : const SizedBox.shrink();
    }

    final reasoningWidgets = _buildTimelineWidgets(
      parsed.reasoningTimeline,
      fontSize: (_fontSize - 1).clamp(11.0, _fontSize).toDouble(),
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
      widgets.add(Skeletonizer.zone(child: Bone.multiText()));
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
