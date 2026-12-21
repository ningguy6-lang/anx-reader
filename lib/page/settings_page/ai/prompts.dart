import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/enums/ai_prompts.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/models/user_prompt.dart';
import 'package:anx_reader/page/settings_page/ai_privacy.dart';
import 'package:anx_reader/providers/ai_providers.dart';
import 'package:anx_reader/service/ai/prompt_draft.dart';
import 'package:anx_reader/providers/user_prompts.dart';
import 'package:anx_reader/widgets/ai/selection_prompt_dialog.dart';
import 'package:anx_reader/widgets/ai/thinking.dart';
import 'package:anx_reader/widgets/settings/setting_focus.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'surface.dart';

String promptLabel(L10n l, AiPrompts prompt) => switch (prompt) {
  AiPrompts.test => l.settingsAiPromptTest,
  AiPrompts.summaryTheChapter => l.settingsAiPromptSummaryTheChapter,
  AiPrompts.summaryTheBook => l.settingsAiPromptSummaryTheBook,
  AiPrompts.summaryThePreviousContent =>
    l.settingsAiPromptSummaryThePreviousContent,
  AiPrompts.translate => l.selectionPrompt,
  AiPrompts.fullTextTranslate => l.settingsAiPromptFullTextTranslate,
  AiPrompts.mindmap => l.settingsAiPromptMindmap,
  AiPrompts.readingAnalysis => l.chinese ? '阅读统计分析' : 'Reading analysis',
};

class AiTemplatesPane extends ConsumerWidget {
  const AiTemplatesPane({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = L10n.of(context);
    ref.watch(aiProvidersProvider);
    final registry = ref.read(aiProvidersProvider.notifier);
    final provider = registry.getSelectedProvider();
    final prefs = Prefs();

    Widget entry(AiPrompts id, IconData icon) {
      final name = promptLabel(l, id);
      final edited = prefs.getAiPrompt(id).trim() != id.getPrompt().trim();
      Future<void> edit({bool generate = false}) async {
        final changed = await editSelectionPrompt(
          context,
          identifier: id,
          variables: id == AiPrompts.translate ? null : id.slots,
          title: name,
          providers: registry,
          describeFirst: generate,
        );
        if (changed && context.mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text(l.commonSaved)));
        }
      }

      return AiRow(
        name,
        key: ValueKey('ai-template-${id.name}'),
        icon: icon,
        anchor: id == AiPrompts.readingAnalysis ? '阅读统计分析' : name,
        description: edited ? (l.chinese ? '已修改' : 'Customized') : null,
        onTap: edit,
        trailing: TextButton.icon(
          key: ValueKey('ai-generate-${id.name}'),
          onPressed: () => edit(generate: true),
          icon: const Icon(Icons.auto_awesome_outlined, size: 17),
          label: Text(l.chinese ? 'AI 生成' : 'Generate'),
        ),
      );
    }

    return ListenableBuilder(
      listenable: Prefs(),
      builder: (context, _) => AiPane(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AiGroup(
              children: [
                PromptGenerationConsent(
                  recipient: provider?.canSend == true
                      ? '${provider!.title} · ${provider.model}'
                      : null,
                ),
              ],
            ),
            SettingFocus.mark(
              context,
              l.settingsAiPrompt,
              AiGroup(
                title: l.chinese ? '阅读' : 'Reading',
                children: [
                  entry(AiPrompts.summaryTheChapter, Icons.subject_rounded),
                  entry(AiPrompts.summaryTheBook, Icons.menu_book_rounded),
                  entry(
                    AiPrompts.summaryThePreviousContent,
                    Icons.history_rounded,
                  ),
                  entry(AiPrompts.mindmap, Icons.account_tree_outlined),
                ],
              ),
            ),
            AiGroup(
              title: l.chinese ? '翻译' : 'Translation',
              children: [
                entry(AiPrompts.translate, Icons.translate_rounded),
                entry(AiPrompts.fullTextTranslate, Icons.article_outlined),
              ],
            ),
            AiGroup(
              title: l.chinese ? '统计与服务' : 'Analysis and service',
              children: [
                entry(AiPrompts.readingAnalysis, Icons.insights_rounded),
                entry(AiPrompts.test, Icons.network_check_rounded),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

enum _Action { up, down, delete }

class AiPersonalPromptsPane extends ConsumerWidget {
  const AiPersonalPromptsPane({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = L10n.of(context);
    final zh = l.chinese;
    final prompts = ref.watch(userPromptsProvider);
    final notifier = ref.read(userPromptsProvider.notifier);
    Future<void> edit([UserPrompt? prompt]) async {
      final value = await showDialog<({String name, String content})>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _EditPrompt(prompt),
      );
      if (value == null || !context.mounted) return;
      if (prompt == null) {
        notifier.addPrompt(name: value.name, content: value.content);
      } else {
        notifier.updatePrompt(
          prompt.copyWith(name: value.name, content: value.content),
        );
      }
    }

    Widget row(UserPrompt prompt, int index) {
      return AiRow(
        prompt.name,
        key: ValueKey('ai-prompt-${prompt.id}'),
        description:
            prompt.content
                .replaceAll(RegExp(r'\s+'), ' ')
                .characters
                .take(42)
                .toString() +
            (prompt.content.characters.length > 42 ? '…' : ''),
        onTap: () => edit(prompt),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Semantics(
              label: prompt.name,
              child: Switch.adaptive(
                value: prompt.enabled,
                onChanged: (_) => notifier.toggleEnabled(prompt.id),
              ),
            ),
            PopupMenuButton<_Action>(
              key: ValueKey('ai-prompt-actions-${prompt.id}'),
              itemBuilder: (_) => [
                PopupMenuItem(
                  value: _Action.up,
                  enabled: index > 0,
                  child: Text(zh ? '上移' : 'Move up'),
                ),
                PopupMenuItem(
                  value: _Action.down,
                  enabled: index + 1 < prompts.length,
                  child: Text(zh ? '下移' : 'Move down'),
                ),
                PopupMenuItem(
                  value: _Action.delete,
                  child: Text(
                    l.commonDelete,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
              ],
              onSelected: (action) async {
                if (action != _Action.delete) {
                  notifier.movePrompt(prompt.id, action == _Action.up);
                } else if (await confirmAiChange(
                      context,
                      zh ? '删除「${prompt.name}」？' : 'Delete “${prompt.name}”?',
                      l.commonDelete,
                    ) &&
                    context.mounted) {
                  notifier.deletePrompt(prompt.id);
                }
              },
            ),
          ],
        ),
      );
    }

    return AiPane(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SettingFocus.mark(
            context,
            l.settingsAiUserPrompts,
            AiHeading(
              zh
                  ? '已启用 ${prompts.where((p) => p.enabled).length} 项'
                  : '${prompts.where((p) => p.enabled).length} enabled',
              action: FilledButton.tonalIcon(
                key: const ValueKey('ai-add-prompt'),
                onPressed: () => edit(),
                icon: const Icon(Icons.add, size: 18),
                label: Text(l.settingsAiUserPromptsAdd),
              ),
            ),
          ),
          AiGroup(
            inset: 16,
            children: [
              if (prompts.isEmpty)
                AiRow(
                  zh ? '把常用的提问保存到这里' : 'Save the questions you use often',
                  icon: Icons.bolt_rounded,
                  description: zh
                      ? '启用后可从助手的闪电按钮插入草稿。'
                      : 'Enabled prompts appear in the assistant’s shortcuts.',
                )
              else
                for (final (index, prompt) in prompts.indexed)
                  row(prompt, index),
            ],
          ),
          if (prompts.isNotEmpty)
            Padding(
              padding: const EdgeInsets.all(6),
              child: Text(
                zh ? '点名称编辑，开关控制是否出现在快捷任务中。' : 'Select a prompt to edit it. Switch it on to show it in shortcuts.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
        ],
      ),
    );
  }
}

class _EditPrompt extends StatefulWidget {
  const _EditPrompt(this.prompt);
  final UserPrompt? prompt;
  @override
  State<_EditPrompt> createState() => _EditPromptState();
}

class _EditPromptState extends State<_EditPrompt> {
  final form = GlobalKey<FormState>();
  late String name, content;

  @override
  Widget build(BuildContext context) {
    final l = L10n.of(context);
    String? requiredText(String? text) =>
        text == null || text.trim().isEmpty ? l.commonInputCannotBeEmpty : null;
    return AlertDialog(
      scrollable: true,
      insetPadding: const EdgeInsets.all(16),
      title: Text(
        widget.prompt == null
            ? l.settingsAiUserPromptsAdd
            : (l.chinese ? '编辑提示词' : 'Edit prompt'),
      ),
      content: SizedBox(
        width: 480,
        child: Form(
          key: form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                key: const ValueKey('ai-prompt-name'),
                initialValue: widget.prompt?.name,
                autofocus: widget.prompt == null,
                textInputAction: TextInputAction.next,
                decoration: InputDecoration(
                  labelText: l.settingsAiUserPromptsName,
                  border: const OutlineInputBorder(),
                ),
                maxLength: 50,
                validator: requiredText,
                onSaved: (text) => name = text!.trim(),
              ),
              const SizedBox(height: 10),
              TextFormField(
                key: const ValueKey('ai-prompt-content'),
                initialValue: widget.prompt?.content,
                decoration: InputDecoration(
                  labelText: l.settingsAiUserPromptsContent,
                  alignLabelWithHint: true,
                  border: const OutlineInputBorder(),
                ),
                minLines: 4,
                maxLines: 10,
                maxLength: 2000,
                validator: requiredText,
                onSaved: (text) => content = text!.trim(),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l.commonCancel),
        ),
        FilledButton(
          onPressed: () {
            if (!form.currentState!.validate()) return;
            form.currentState!.save();
            Navigator.pop(context, (name: name, content: content));
          },
          child: Text(l.commonSave),
        ),
      ],
    );
  }
}
