import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/enums/ai_prompts.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:flutter/material.dart';

Future<bool> editSelectionPrompt(
  BuildContext context, {
  AiPrompts identifier = AiPrompts.translate,
  List<String>? variables,
}) async {
  return await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _SelectionPromptDialog(identifier, variables),
      ) ??
      false;
}

class _SelectionPromptDialog extends StatefulWidget {
  const _SelectionPromptDialog(this.identifier, this.variables);
  final AiPrompts identifier;
  final List<String>? variables;

  @override
  State<_SelectionPromptDialog> createState() => _SelectionPromptDialogState();
}

class _SelectionPromptDialogState extends State<_SelectionPromptDialog> {
  bool _saving = false, _error = false;
  late final controller = TextEditingController(
    text: Prefs().getAiPrompt(widget.identifier),
  );

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  void _insert(String variable) {
    final selection = controller.selection;
    final start = selection.isValid ? selection.start : controller.text.length;
    final end = selection.isValid ? selection.end : start;
    controller.value = TextEditingValue(
      text: controller.text.replaceRange(start, end, variable),
      selection: TextSelection.collapsed(offset: start + variable.length),
    );
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() => _saving = true);
    final text = controller.text.trim();
    final saved = Prefs().getAiPrompt(widget.identifier).trim();
    final original = widget.identifier.getPrompt().trim();
    final updated = text.isEmpty ? original : text;
    if (updated != saved) {
      final ok = await (updated == original
          ? Prefs().deleteAiPrompt(widget.identifier)
          : Prefs().saveAiPrompt(widget.identifier, updated));
      if (!mounted) return;
      if (!ok) {
        setState(() {
          _error = true;
          _saving = false;
        });
        return;
      }
    }
    Navigator.pop(context, updated != saved);
  }

  @override
  Widget build(BuildContext context) {
    final labels = L10n.of(context);
    return PopScope(
      canPop: !_saving,
      child: AlertDialog(
        scrollable: true,
        title: Text(
          widget.variables == null ? labels.selectionPrompt : labels.commonEdit,
        ),
        content: SizedBox(
          width: 460,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (widget.variables == null) Text(labels.selectionPromptHint),
              if (_error) Text(labels.commonError),
              const SizedBox(height: 12),
              TextField(
                key: const ValueKey('selection-prompt-input'),
                controller: controller,
                minLines: 4,
                enabled: !_saving,
                maxLines: 9,
                decoration: const InputDecoration(border: OutlineInputBorder()),
              ),
              Wrap(
                children: [
                  for (final name
                      in widget.variables ??
                          const [
                            'text',
                            'to_locale',
                            'from_locale',
                            'contextText',
                          ])
                    TextButton(
                      onPressed: _saving ? null : () => _insert('{{$name}}'),
                      child: Text('{{$name}}'),
                    ),
                ],
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: _saving
                ? null
                : () => controller.text = widget.identifier.getPrompt().trim(),
            child: Text(labels.commonReset),
          ),
          TextButton(
            onPressed: _saving ? null : () => Navigator.pop(context, false),
            child: Text(labels.commonCancel),
          ),
          FilledButton(
            onPressed: _saving ? null : _save,
            child: Text(labels.commonSave),
          ),
        ],
      ),
    );
  }
}
