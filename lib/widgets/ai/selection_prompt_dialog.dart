import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/enums/ai_prompts.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/models/ai_provider.dart';
import 'package:anx_reader/page/settings_page/ai_privacy.dart';
import 'package:anx_reader/providers/ai_providers.dart';
import 'package:anx_reader/service/ai/prompt_draft.dart';
import 'package:anx_reader/widgets/ai/provider_picker.dart';
import 'package:anx_reader/widgets/ai/request_error.dart';
import 'package:anx_reader/widgets/ai/thinking.dart';
import 'package:flutter/material.dart';

Future<bool> editSelectionPrompt(
  BuildContext context, {
  AiPrompts identifier = AiPrompts.translate,
  List<String>? variables,
  String? title,
  AiProviders? providers,
  bool describeFirst = false,
}) async {
  return await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _SelectionPromptDialog(
          identifier,
          variables,
          title,
          providers,
          describeFirst,
        ),
      ) ??
      false;
}

class _SelectionPromptDialog extends StatefulWidget {
  const _SelectionPromptDialog(
    this.identifier,
    this.variables,
    this.title,
    this.providers,
    this.describeFirst,
  );
  final AiProviders? providers;
  final bool describeFirst;
  final String? title;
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

  PromptDraft? _run;
  final _requirements = TextEditingController();
  late bool _describing = widget.describeFirst && widget.providers != null;
  bool _returnToEditor = false;
  TextEditingValue? _previous;
  String? _problem;
  bool get _locked => _saving || _run != null;

  @override
  void dispose() {
    _run?.cancel();
    _requirements.dispose();
    controller.dispose();
    super.dispose();
  }

  void _stop() {
    _run?.cancel();
    setState(() => _run = null);
  }

  void _backToEditor() {
    _run?.cancel();
    setState(() {
      _run = null;
      _problem = null;
      _describing = false;
    });
  }

  Future<void> _generate(AiProvider recipient) async {
    final route = ModalRoute.of(context);
    final registry = widget.providers!;
    final l = L10n.of(context);
    bool current() =>
        mounted &&
        route?.isCurrent == true &&
        registry.getSelectedProvider() == recipient;
    final requirements = _requirements.text.trim();
    if (_locked ||
        !_describing ||
        requirements.isEmpty ||
        !recipient.canSend ||
        !current() ||
        !Prefs().aiPrivacy.canGeneratePrompt) {
      return;
    }

    FocusScope.of(context).unfocus();
    late final PromptDraft run;
    run = PromptDraft(recipient, active: () => _run == run && current());
    final before = controller.value;
    setState(() {
      _run = run;
      _problem = null;
      _error = false;
    });
    try {
      final value = await run.generate(
        widget.identifier,
        requirements: requirements,
        chinese: l.chinese,
      );
      if (!current() || _run != run) return;
      _describing = false;
      _previous = before;
      controller.value = TextEditingValue(
        text: value,
        selection: const TextSelection.collapsed(offset: 0),
      );
      registry.advanceKeyIndex(recipient.id, sent: recipient);
    } catch (error) {
      if (!mounted || _run != run || route?.isCurrent != true) return;
      _problem = current()
          ? aiRequestError(l, error)
          : (l.chinese
                ? '对话模型已更改，请重新生成。'
                : 'The chat model changed. Generate again.');
    } finally {
      if (mounted && _run == run) setState(() => _run = null);
    }
  }

  String _example(bool zh) => switch (widget.identifier) {
    AiPrompts.summaryTheChapter => zh ? '例如，只列三点，每点一句话，重点写人物的选择，不剧透后文。' : 'Use three one-sentence bullets about the characters’ choices. Avoid spoilers.',
    AiPrompts.summaryTheBook => zh ? '例如，先用一句话概括全书，再列出作者的三个核心观点和各自的依据。' : 'Start with one sentence, then list three main ideas and their evidence.',
    AiPrompts.summaryThePreviousContent => zh ? '例如，用两句话提醒我上次读到哪里，最后留下一个悬念。' : 'Remind me where I left off in two sentences. End on an open question.',
    AiPrompts.translate => zh ? '例如，按上下文翻译，语气自然，保留人名和专业术语的原文。' : 'Use natural wording and keep names and technical terms in the original language.',
    AiPrompts.fullTextTranslate => zh ? '例如，保留原文分段，用出版物的书面语，统一全书的术语。' : 'Use a formal style, consistent terminology and the original paragraph breaks.',
    AiPrompts.mindmap => zh ? '例如，按人物、事件和线索分三支，每支最多两层，用短语标注。' : 'Group characters, events and clues into three branches with two levels each.',
    AiPrompts.readingAnalysis => zh ? '例如，对比工作日和周末的阅读节奏，给我两条下周能做到的建议。' : 'Compare weekday and weekend reading. Suggest two changes for next week.',
    AiPrompts.test => zh ? '例如，连接成功时只回复一句简短的问候，不要自我介绍。' : 'Confirm the connection with one short greeting. Skip the introduction.',
  };

  Widget _requirementsDialog(L10n l, String title) {
    final zh = l.chinese;
    final theme = Theme.of(context);
    return ListenableBuilder(
      listenable: Prefs(),
      builder: (context, _) {
        final recipient = widget.providers!.getSelectedProvider();
        final allowed = Prefs().aiPrivacy.canGeneratePrompt;
        return AlertDialog(
          scrollable: true,
          insetPadding: const EdgeInsets.symmetric(
            horizontal: 16,
            vertical: 24,
          ),
          title: Text(title),
          content: SizedBox(
            width: 540,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  key: const ValueKey('prompt-requirements'),
                  controller: _requirements,
                  autofocus: true,
                  enabled: !_locked,
                  minLines: 3,
                  maxLines: 6,
                  maxLength: PromptDraft.maxRequirements,
                  textInputAction: TextInputAction.newline,
                  decoration: InputDecoration(
                    labelText: zh ? '想要的效果' : 'Desired result',
                    floatingLabelBehavior: FloatingLabelBehavior.always,
                    alignLabelWithHint: true,
                    hintText: _example(zh),
                    hintMaxLines: 4,
                    border: const OutlineInputBorder(),
                  ),
                ),
                if (_run != null) ...[
                  Text(zh ? '正在生成提示词…' : 'Generating prompt…'),
                  const SizedBox(height: 8),
                  const LinearProgressIndicator(),
                ] else ...[
                  if (recipient == null || !recipient.canSend)
                    TextButton.icon(
                      key: const ValueKey('prompt-configure-model'),
                      onPressed: () => openAiProviderSettings(
                        context,
                        providerId: recipient?.id,
                        showApiKeys:
                            recipient != null && !recipient.hasValidKey,
                      ),
                      icon: const Icon(Icons.tune_rounded),
                      label: Text(
                        zh ? '先配置对话模型和密钥' : 'Set up a chat model and API key',
                      ),
                    )
                  else
                    Text(
                      '${recipient.title} · ${recipient.model}',
                      style: theme.textTheme.bodyMedium,
                    ),
                  if (!allowed)
                    const PromptGenerationConsent()
                  else
                    Text(
                      zh ? '仅发送你填写的要求和任务说明。生成后可编辑，保存后生效。' : 'Only your requirements and task instructions are sent. Review the draft before saving.',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  if (_problem != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      _problem!,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.error,
                      ),
                    ),
                  ],
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: _returnToEditor
                  ? _backToEditor
                  : () => Navigator.pop(context, false),
              child: Text(
                _returnToEditor
                    ? (zh ? '返回编辑' : 'Back to editor')
                    : l.commonCancel,
              ),
            ),
            if (_run != null)
              FilledButton.tonal(
                key: const ValueKey('stop-prompt-generation'),
                onPressed: _stop,
                child: Text(zh ? '停止' : 'Stop'),
              )
            else
              ValueListenableBuilder<TextEditingValue>(
                valueListenable: _requirements,
                builder: (context, value, _) => FilledButton.icon(
                  key: const ValueKey('generate-prompt-draft'),
                  onPressed:
                      allowed &&
                          recipient != null &&
                          recipient.canSend &&
                          value.text.trim().isNotEmpty
                      ? () => _generate(recipient)
                      : null,
                  icon: const Icon(Icons.auto_awesome_outlined, size: 17),
                  label: Text(
                    _previous == null
                        ? (zh ? '生成提示词' : 'Generate prompt')
                        : (zh ? '重新生成' : 'Regenerate'),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _generationControls(L10n l) {
    final zh = l.chinese;
    final generated = _previous != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            FilledButton.tonalIcon(
              key: const ValueKey('describe-prompt'),
              onPressed: _locked
                  ? null
                  : () => setState(() {
                      _describing = true;
                      _returnToEditor = true;
                    }),
              icon: const Icon(Icons.auto_awesome_outlined, size: 17),
              label: Text(
                generated
                    ? (zh ? '调整要求' : 'Edit requirements')
                    : (zh ? 'AI 生成' : 'Generate'),
              ),
            ),
            if (generated)
              TextButton.icon(
                key: const ValueKey('undo-prompt-generation'),
                icon: const Icon(Icons.undo_rounded, size: 16),
                label: Text(zh ? '撤销生成' : 'Undo'),
                onPressed: _locked
                    ? null
                    : () => setState(() {
                        controller.value = _previous!;
                        _previous = null;
                      }),
              ),
          ],
        ),
        if (generated)
          Text(
            zh ? '草稿可直接修改，保存后生效。' : 'Edit the draft and save to apply.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
      ],
    );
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
    if (_locked) return;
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
    final title =
        widget.title ??
        (widget.variables == null ? labels.selectionPrompt : labels.commonEdit);
    final backToEditor = _describing && _returnToEditor;
    return PopScope(
      canPop: !_saving && !backToEditor,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) _run?.cancel();
        if (!didPop && backToEditor) _backToEditor();
      },
      child: _describing
          ? _requirementsDialog(labels, title)
          : AlertDialog(
              scrollable: true,
              insetPadding: const EdgeInsets.symmetric(
                horizontal: 16,
                vertical: 24,
              ),
              title: Text(title),
              content: SizedBox(
                width: 540,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (widget.providers != null) _generationControls(labels),
                    if (widget.variables == null)
                      Text(labels.selectionPromptHint),
                    if (_error) Text(labels.commonError),
                    const SizedBox(height: 12),
                    TextField(
                      key: const ValueKey('selection-prompt-input'),
                      controller: controller,
                      minLines: 4,
                      enabled: !_locked,
                      maxLines: 9,
                      decoration: const InputDecoration(
                        border: OutlineInputBorder(),
                      ),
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
                            onPressed: _locked
                                ? null
                                : () => _insert('{{$name}}'),
                            child: Text('{{$name}}'),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: _locked
                      ? null
                      : () => setState(() {
                          _previous = null;
                          _problem = null;
                          controller.text = widget.identifier
                              .getPrompt()
                              .trim();
                        }),
                  child: Text(labels.commonReset),
                ),
                TextButton(
                  onPressed: _saving
                      ? null
                      : () => Navigator.pop(context, false),
                  child: Text(labels.commonCancel),
                ),
                FilledButton(
                  onPressed: _locked ? null : _save,
                  child: Text(labels.commonSave),
                ),
              ],
            ),
    );
  }
}
