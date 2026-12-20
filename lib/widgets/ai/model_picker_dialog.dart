import 'package:anx_reader/widgets/ai/request_error.dart';
import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/models/ai_provider.dart';
import 'package:anx_reader/service/ai/ai_model_service.dart';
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

class _ModelPickerDialog extends StatefulWidget {
  const _ModelPickerDialog({
    required this.provider,
    this.currentModel,
    this.confirmLabel,
    this.isCurrent,
  });

  final AiProvider provider;
  final String? currentModel;
  final String? confirmLabel;
  final bool Function()? isCurrent;

  @override
  State<_ModelPickerDialog> createState() => _ModelPickerDialogState();
}

class _ModelPickerDialogState extends State<_ModelPickerDialog> {
  late TextEditingController _controller;
  List<String>? _fetchedModels;
  bool _isFetching = false;
  String? _fetchError;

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
      } else if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.pop(context);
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
    final compact = MediaQuery.sizeOf(context).width < 500;
    final input = TextField(
      controller: _controller,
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
      title: Text(l10n.aiModelSwitchTitle),
      contentPadding: const EdgeInsets.fromLTRB(24, 16, 24, 0),
      content: SizedBox(
        width: 460,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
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

            // Fetched model list
            if (_fetchedModels != null && _fetchedModels!.isNotEmpty) ...[
              Padding(
                padding: const EdgeInsets.only(top: 12, bottom: 4),
                child: Text(
                  l10n.aiModelOrSelectBelow,
                  style: theme.textTheme.bodySmall,
                ),
              ),
              SizedBox(
                height: (56.0 * _fetchedModels!.length).clamp(
                  0.0,
                  MediaQuery.sizeOf(context).height * .35,
                ),
                child: ListView.builder(
                  primary: false,
                  itemCount: _fetchedModels!.length,
                  itemBuilder: (context, index) {
                    final modelId = _fetchedModels![index];
                    final isSelected = _controller.text == modelId;
                    return ListTile(
                      dense: true,
                      title: Text(modelId),
                      selected: isSelected,
                      selectedColor: theme.colorScheme.primary,
                      onTap: () {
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
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.commonCancel),
        ),
        TextButton(
          onPressed: () {
            final text = _controller.text.trim();
            Navigator.pop(context, text.isEmpty ? null : text);
          },
          child: Text(widget.confirmLabel ?? l10n.commonConfirm),
        ),
      ],
    );
  }
}
