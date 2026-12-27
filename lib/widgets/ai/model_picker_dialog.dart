import 'package:anx_reader/widgets/ai/request_error.dart';
import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/models/ai_provider.dart';
import 'package:anx_reader/providers/ai_providers.dart';
import 'package:anx_reader/service/ai/ai_model_service.dart';
import 'package:anx_reader/widgets/ai/thinking.dart';
import 'package:anx_reader/service/ai/model_gateway.dart';
import 'package:anx_reader/widgets/common/anx_button.dart';
import 'package:flutter/material.dart';

/// A dialog that lets the user either type a model name manually or pick one
/// from the provider's OpenAI or Anthropic models endpoint.
///
/// Returns the selected/entered model string, or `null` if cancelled.
Future<String?> showModelPickerDialog({
  required BuildContext context,
  required AiProvider provider,
  String? currentModel,
  String? confirmLabel,
  bool Function()? isCurrent,
}) {
  return showDialog<String>(
    context: context,
    builder: (context) => _ModelPickerDialog(
      provider: provider,
      currentModel: currentModel,
      confirmLabel: confirmLabel,
      isCurrent: isCurrent,
    ),
  );
}

/// Provider changes stay in this route until the user explicitly saves.
/// Give each provider its own field, fetched list and in-memory draft.
Future<AiModelSelection?> showDefaultModelPicker({
  required BuildContext context,
  required DefaultModelEdit edit,
  required AiProvider? initial,
  required VoidCallback onManage,
  VoidCallback? onClear,
}) async {
  final l = L10n.of(context);
  final zh = l.chinese;
  final title = edit.forImage
      ? l.aiDefaultImageModel
      : (zh ? '对话模型' : 'Chat model');
  final drafts = <String, String>{};
  AiProvider? selected = initial;
  final result = await showDialog<String>(
    context: context,
    builder: (dialog) => StatefulBuilder(
      builder: (context, rebuild) {
        void manage() {
          Navigator.pop(dialog);
          onManage();
        }

        Widget? clear() => onClear == null
            ? null
            : TextButton(
                key: const ValueKey('ai-clear-image'),
                onPressed: () {
                  Navigator.pop(dialog);
                  onClear();
                },
                child: Text(zh ? '清除默认' : 'Clear default'),
              );
        void choose(AiProvider account) {
          if (account != selected) rebuild(() => selected = account);
        }

        final account = selected;
        if (account == null) {
          return AlertDialog(
            title: Text(title),
            scrollable: true,
            content: SizedBox(
              width: 420,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    edit.providers.isEmpty
                        ? (zh ? '请先添加或启用供应商' : 'Add or enable a provider first')
                        : (zh ? '选择供应商' : 'Choose a provider'),
                  ),
                  for (final item in edit.providers)
                    ListTile(
                      key: ValueKey('ai-choice-${item.id}'),
                      title: Text(item.title),
                      subtitle: Text(
                        _host(item),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: () => choose(item),
                    ),
                ],
              ),
            ),
            actions: [
              if (clear() case final action?) action,
              TextButton(onPressed: manage, child: Text(l.settingsAiProviders)),
              TextButton(
                onPressed: () => Navigator.pop(dialog),
                child: Text(l.commonCancel),
              ),
            ],
          );
        }
        final providerMenu = PopupMenuButton<String>(
          key: const ValueKey('ai-default-service'),
          tooltip: zh ? '选择供应商' : 'Choose provider',
          position: PopupMenuPosition.under,
          onSelected: (id) =>
              choose(edit.providers.singleWhere((p) => p.id == id)),
          itemBuilder: (_) => [
            for (final item in edit.providers)
              CheckedPopupMenuItem(
                key: ValueKey('ai-choice-${item.id}'),
                value: item.id,
                checked: item.id == account.id,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    Text(
                      _host(item),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
            const PopupMenuDivider(),
            PopupMenuItem(onTap: manage, child: Text(l.settingsAiProviders)),
          ],
          child: ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(
              account.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Text(
              _host(account),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: const Icon(Icons.keyboard_arrow_down_rounded),
          ),
        );
        return _ModelPickerDialog(
          key: ValueKey(account.id),
          provider: account,
          title: title,
          providerMenu: providerMenu,
          extraAction: clear(),
          currentModel: drafts[account.id] ?? edit.initialModel(account),
          onDraft: (model) => drafts[account.id] = model,
          confirmLabel: edit.forImage ? l.aiSetDefaultImageModel : l.commonSave,
          isCurrent: () => edit.isCurrent(account),
        );
      },
    ),
  );
  final account = selected;
  if (result == null || account == null) return null;
  return (account: account, model: result);
}

String _host(AiProvider provider) => Uri.tryParse(provider.url)?.host ?? '';

class _ModelPickerDialog extends StatefulWidget {
  const _ModelPickerDialog({
    super.key,
    this.title,
    this.providerMenu,
    this.extraAction,
    this.onDraft,
    required this.provider,
    this.currentModel,
    this.confirmLabel,
    this.isCurrent,
  });

  final String? title;
  final Widget? providerMenu, extraAction;
  final ValueChanged<String>? onDraft;
  final AiProvider provider;
  final String? currentModel;
  final String? confirmLabel;
  final bool Function()? isCurrent;

  @override
  State<_ModelPickerDialog> createState() => _ModelPickerDialogState();
}

class _ModelPickerDialogState extends State<_ModelPickerDialog> {
  late final TextEditingController _controller;
  List<String>? _fetchedModels;
  bool _isFetching = false;
  String? _fetchError;
  String _filter = '';

  bool get _canFetch =>
      widget.provider.protocol != AiProtocol.gemini &&
      widget.provider.hasValidKey &&
      widget.provider.url.isNotEmpty;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.currentModel ?? '');
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _confirm() {
    final model = _controller.text.trim();
    if (model.isNotEmpty) Navigator.pop(context, model);
  }

  Future<void> _fetchModels() async {
    bool active() =>
        mounted &&
        ModalRoute.of(context)?.isCurrent == true &&
        (widget.isCurrent?.call() ?? true);
    FocusScope.of(context).unfocus();
    setState(() {
      _isFetching = true;
      _fetchError = null;
      _fetchedModels = null;
    });

    try {
      await ModelGateway.window.reserve(Prefs().aiRpm, active);
      if (!active()) throw StateError('服务配置已更新');
      final apiKey = widget.provider.currentApiKey ?? '';
      final models = await fetchAiModels(
        providerId: widget.provider.id,
        url: widget.provider.url,
        apiKey: apiKey,
        protocol: widget.provider.protocol,
        exact: isCustomAiProfile(widget.provider.id),
      );
      if (active()) {
        setState(() {
          _fetchedModels = models;
          _isFetching = false;
          if (models.isEmpty) {
            _fetchError = L10n.of(context).settingsAiProviderNoModelsFound;
          }
        });
      } else if (mounted) {
        // A provider menu may be open over this dialog. Discard late data
        // without leaving the underlying fetch button in a loading state.
        setState(() => _isFetching = false);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isFetching = false;
          _fetchError = L10n.of(context).settingsAiProviderFetchModelsFailed(
            aiRequestError(L10n.of(context), e),
          );
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final theme = Theme.of(context);
    final compact =
        MediaQuery.sizeOf(context).width < 500 ||
        MediaQuery.textScalerOf(context).scale(14) > 18;
    final matching =
        _fetchedModels
            ?.where((id) => id.toLowerCase().contains(_filter))
            .toList() ??
        const <String>[];
    final input = TextField(
      key: const ValueKey('ai-model-name'),
      controller: _controller,
      onChanged: (text) {
        widget.onDraft?.call(text);
        setState(
          () =>
              _filter = _fetchedModels == null ? '' : text.trim().toLowerCase(),
        );
      },
      textInputAction: TextInputAction.done,
      decoration: InputDecoration(
        labelText: l10n.aiModelEnterManually,
        border: const OutlineInputBorder(),
        isDense: true,
      ),
      autocorrect: false,
      enableSuggestions: false,
      autofocus: !_canFetch,
    );

    return AlertDialog(
      scrollable: true,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      title: Text(widget.title ?? l10n.aiModelSwitchTitle),
      contentPadding: const EdgeInsets.fromLTRB(24, 16, 24, 0),
      content: SizedBox(
        width: 460,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            widget.providerMenu ??
                Text(widget.provider.title, style: theme.textTheme.labelLarge),
            const SizedBox(height: 12),
            Flex(
              direction: compact ? Axis.vertical : Axis.horizontal,
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: compact
                  ? CrossAxisAlignment.stretch
                  : CrossAxisAlignment.center,
              children: [
                if (compact) input else Expanded(child: input),
                if (_canFetch) ...[
                  const SizedBox(width: 8, height: 8),
                  AnxButton(
                    key: const ValueKey('ai-fetch-models'),
                    onPressed: _isFetching ? null : _fetchModels,
                    isLoading: _isFetching,
                    child: Text(l10n.settingsAiProviderFetchModels),
                  ),
                ],
              ],
            ),

            // Error message
            if (_fetchError != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  _fetchError!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.error,
                  ),
                ),
              ),

            if (matching.isEmpty && (_fetchedModels?.isNotEmpty ?? false))
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(
                  l10n.chinese
                      ? '未找到匹配模型，可直接保存输入的名称。'
                      : 'No matches. You can save the name you typed.',
                ),
              ),
            if (matching.isNotEmpty) ...[
              Padding(
                padding: const EdgeInsets.only(top: 12, bottom: 4),
                child: Text(
                  l10n.chinese
                      ? '输入关键词筛选，或点选模型'
                      : 'Type to filter or select a model',
                  style: theme.textTheme.bodySmall,
                ),
              ),
              SizedBox(
                height: (56.0 * matching.length).clamp(
                  0.0,
                  MediaQuery.sizeOf(context).height * .35,
                ),
                child: ListView.builder(
                  primary: false,
                  itemCount: matching.length,
                  itemBuilder: (context, index) {
                    final modelId = matching[index];
                    final isSelected = _controller.text == modelId;
                    return ListTile(
                      dense: true,
                      title: Text(modelId),
                      selected: isSelected,
                      selectedColor: theme.colorScheme.primary,
                      onTap: () {
                        widget.onDraft?.call(modelId);
                        setState(() => _controller.text = modelId);
                      },
                    );
                  },
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        if (widget.extraAction case final action?) action,
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.commonCancel),
        ),
        FilledButton(
          key: const ValueKey('ai-save-model'),
          onPressed: _controller.text.trim().isEmpty ? null : _confirm,
          child: Text(widget.confirmLabel ?? l10n.commonConfirm),
        ),
      ],
    );
  }
}
