import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/enums/ai_prompts.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:flutter/material.dart';

Future<bool> editSelectionPrompt(BuildContext context) async {
  return await showDialog<bool>(
        context: context,
        builder: (_) => const _SelectionPromptDialog(),
      ) ??
      false;
}

class _SelectionPromptDialog extends StatefulWidget {
  const _SelectionPromptDialog();

  @override
  State<_SelectionPromptDialog> createState() => _SelectionPromptDialogState();
}

class _SelectionPromptDialogState extends State<_SelectionPromptDialog> {
  final controller = TextEditingController(
    text: Prefs().getAiPrompt(AiPrompts.translate),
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

  void _save() {
    final text = controller.text.trim();
    final saved = Prefs().getAiPrompt(AiPrompts.translate).trim();
    final original = AiPrompts.translate.getPrompt().trim();
    final updated = text.isEmpty ? original : text;
    if (updated != saved) {
      if (updated == original) {
        Prefs().deleteAiPrompt(AiPrompts.translate);
      } else {
        Prefs().saveAiPrompt(AiPrompts.translate, updated);
      }
    }
    Navigator.pop(context, updated != saved);
  }

  @override
  Widget build(BuildContext context) {
    final labels = L10n.of(context);
    return AlertDialog(
      scrollable: true,
      title: Text(labels.selectionPrompt),
      content: SizedBox(
        width: 460,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(labels.selectionPromptHint),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('selection-prompt-input'),
              controller: controller,
              minLines: 4,
              maxLines: 9,
              decoration: const InputDecoration(border: OutlineInputBorder()),
            ),
            Wrap(
              children: [
                for (final name in const [
                  'text',
                  'to_locale',
                  'from_locale',
                  'contextText',
                ])
                  TextButton(
                    onPressed: () => _insert('{{$name}}'),
                    child: Text('{{$name}}'),
                  ),
              ],
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () =>
              controller.text = AiPrompts.translate.getPrompt().trim(),
          child: Text(labels.commonReset),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text(labels.commonCancel),
        ),
        FilledButton(onPressed: _save, child: Text(labels.commonSave)),
      ],
    );
  }
}
