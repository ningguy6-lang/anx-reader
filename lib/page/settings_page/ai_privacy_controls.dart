part of 'ai_privacy.dart';

typedef _SavePrivacy = Future<void> Function(Future<bool> operation);

class _PrivacyOverview extends StatelessWidget {
  const _PrivacyOverview({required this.privacy, required this.save});
  final AiPrivacy privacy;
  final _SavePrivacy save;

  Future<void> _choose(BuildContext context, AiPrivacyPreset preset) async {
    final l = L10n.of(context);
    final zh = l.chinese;
    final prefs = Prefs();
    if (prefs.savingPrivacy || !identical(prefs.aiPrivacy, privacy)) return;
    if (preset != AiPrivacyPreset.off) {
      final all = preset == AiPrivacyPreset.all;
      final scope = l.ruleSummary(privacy.rule(AiData.bookText));
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          scrollable: true,
          title: Text(
            all
                ? (zh ? '开启全部 AI 隐私权限？' : 'Enable all AI permissions?')
                : (zh ? '只共享选中的原文？' : 'Share only selected text?'),
          ),
          content: SizedBox(
            width: 440,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (all) ...[
                  Text(
                    zh ? '使用相关功能时，所选服务可接收以下数据。已批准的工具和自动功能也可使用这些权限。' : 'Selected services can receive the following data, including through approved tools and automatic features.',
                  ),
                  for (final item in AiData.values) ...[
                    const SizedBox(height: 14),
                    Text(
                      l.dataLabel(item),
                      style: Theme.of(dialog).textTheme.titleSmall,
                    ),
                    Text(
                      [
                        l.dataDescription(item),
                        if (item != AiData.promptTemplate)
                          ...AiExtra.values
                              .where((e) => e.data == item)
                              .map(l.extraLabel),
                      ].join(zh ? '。' : '. '),
                    ),
                  ],
                ] else ...[
                  Text(
                    zh ? '仅允许将选中的原文发送给所选服务，用于提问和翻译。已有的自动划词翻译设置仍然生效。' : 'Only selected text can be sent for questions and translation. Automatic selection translation still follows your settings.',
                  ),
                  const SizedBox(height: 12),
                  Text(
                    zh ? '关闭上下文、章节、在线朗读、整份 PDF 上传、笔记、阅读信息和提示词生成，清除其他用途的勾选。' : 'This clears other uses, including context, chapters, online narration, PDF uploads, notes, reading information and prompt generation.',
                  ),
                  const SizedBox(height: 12),
                  Text(zh ? '图书范围 · $scope' : 'Book access · $scope'),
                ],
                const SizedBox(height: 12),
                Text(
                  zh ? '保留图书名单，不会自动批准工具。设置仅在本机生效。' : 'Book lists stay in place. No new tools are approved. Applies to this device only.',
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              key: ValueKey(
                all ? 'privacy-cancel-all' : 'privacy-cancel-selection',
              ),
              onPressed: () => Navigator.pop(dialog, false),
              child: Text(l.commonCancel),
            ),
            FilledButton(
              key: ValueKey(
                all ? 'privacy-confirm-all' : 'privacy-confirm-selection',
              ),
              onPressed: () => Navigator.pop(dialog, true),
              child: Text(
                all
                    ? (zh ? '确认全部开启' : 'Enable all')
                    : (zh ? '仅允许选文' : 'Allow selection only'),
              ),
            ),
          ],
        ),
      );
      if (confirmed != true || !context.mounted) return;
    }
    if (prefs.savingPrivacy || !identical(prefs.aiPrivacy, privacy)) return;
    await save(prefs.applyAiPrivacyPreset(preset, expected: privacy));
  }

  @override
  Widget build(BuildContext context) {
    final l = L10n.of(context);
    final s = ui.AnxTheme.of(context);
    final text = Theme.of(context).textTheme;
    final current = privacy.preset;
    final summary = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          l.chinese ? 'AI 数据权限' : 'AI data access',
          style: text.titleMedium?.copyWith(fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 3),
        Text(
          l.privacySummary(privacy),
          key: const ValueKey('privacy-summary'),
          style: text.bodySmall?.copyWith(color: s.secondary),
        ),
      ],
    );
    Widget shortcut(AiPrivacyPreset preset) {
      final active = preset == current;
      final label = l.privacyShortcut(preset);
      final key = switch (preset) {
        AiPrivacyPreset.off => 'privacy-deny-all',
        AiPrivacyPreset.selection => 'privacy-selection-only',
        AiPrivacyPreset.all => 'privacy-allow-all',
      };
      final radius = s.corners(12);
      return Expanded(
        child: SettingFocus.mark(
          context,
          label,
          Semantics(
            selected: active,
            button: true,
            inMutuallyExclusiveGroup: true,
            child: Material(
              color: active ? s.accent : Colors.transparent,
              borderRadius: radius,
              child: InkWell(
                key: ValueKey(key),
                borderRadius: radius,
                onTap: active || Prefs().savingPrivacy
                    ? null
                    : () => _choose(context, preset),
                child: Container(
                  constraints: const BoxConstraints(minHeight: 44),
                  alignment: Alignment.center,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5,
                    vertical: 8,
                  ),
                  child: Text(
                    label,
                    textAlign: TextAlign.center,
                    style: text.labelLarge?.copyWith(
                      fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                      color: active ? s.onAccent : s.text,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    final choices = DecoratedBox(
      decoration: BoxDecoration(
        color: s.panel,
        borderRadius: s.corners(16),
        border: Border.all(color: s.line),
      ),
      child: Padding(
        padding: const EdgeInsets.all(4),
        child: IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: AiPrivacyPreset.values.map(shortcut).toList(),
          ),
        ),
      ),
    );
    return Padding(
      padding: const EdgeInsets.only(top: 8, bottom: 16),
      child: LayoutBuilder(
        builder: (context, box) {
          final scaled = MediaQuery.textScalerOf(context).scale(14) / 14;
          final choiceWidth =
              (l.chinese ? 316.0 : 388.0) * scaled.clamp(1.0, 2.0);
          if (box.maxWidth >= choiceWidth + 246 * scaled) {
            return Row(
              children: [
                Expanded(child: summary),
                const SizedBox(width: 16),
                SizedBox(width: choiceWidth, child: choices),
              ],
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [summary, const SizedBox(height: 12), choices],
          );
        },
      ),
    );
  }
}

class _PrivacyHelp extends StatelessWidget {
  const _PrivacyHelp();

  @override
  Widget build(BuildContext context) {
    final l = L10n.of(context);
    final zh = l.chinese;
    final style = Theme.of(context).textTheme.bodySmall
        ?.copyWith(color: ui.AnxTheme.of(context).secondary);
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: 4),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 8,
        children: [
          Text(
            zh
                ? '仅在本机生效，不影响普通聊天。'
                : 'Applies on this device. Regular chat stays available.',
            style: style,
          ),
          TextButton(
            key: const ValueKey('privacy-help'),
            onPressed: () => showReaderDialog<void>(
              context: context,
              builder: (dialog) => ReaderDialog(
                title: Text(l.privacyTitle),
                content: Text(
                  zh
                      ? '只有使用相关功能时，允许的内容才会发给所选服务。自动翻译、摘要和已批准的工具会沿用这些权限。已发送的内容无法撤回。\n\n点开一类数据可以设置用途和图书范围。单独关闭一类会保留它的选择。全部关闭会清除用途勾选，保留图书名单和工具设置。\n\n这不会删除书库数据。你主动输入、粘贴或录制的内容仍会按发送操作提交给所选服务。'
                      : 'Your selected services receive permitted content when a feature runs. This includes automatic translation, recaps and approved tools. Sent data cannot be recalled.\n\nOpen a category to choose uses and books. Switching a category off keeps its choices. Turning all off clears uses but keeps book lists and tool settings.\n\nLocal data stays intact. Content you type, paste or record can still be sent when you use those features.',
                ),
                actions: [
                  ReaderDialogAction(
                    label: l.commonOk,
                    onPressed: () => Navigator.pop(dialog),
                  ),
                ],
              ),
            ),
            child: Text(zh ? '隐私说明' : 'How it works'),
          ),
        ],
      ),
    );
  }
}

class _PrivacyCategory extends StatelessWidget {
  const _PrivacyCategory({
    required this.data,
    required this.privacy,
    required this.save,
    required this.expanded,
    required this.onExpand,
    this.loadBooks,
  });

  final AiData data;
  final AiPrivacy privacy;
  final _SavePrivacy save;
  final bool expanded;
  final VoidCallback onExpand;
  final Future<List<Book>> Function()? loadBooks;

  ui.AnxGlyph get _icon => switch (data) {
    AiData.bookText => ui.AnxGlyph.book,
    AiData.notes => ui.AnxGlyph.note,
    AiData.readingInfo => ui.AnxGlyph.chart,
    AiData.promptTemplate => ui.AnxGlyph.spark,
  };

  String _summary(L10n l, bool enabled, AiBookRule rule) {
    final zh = l.chinese;
    if (expanded) return l.dataDescription(data);
    final uses = rule.uses;
    final parts = switch (data) {
      AiData.bookText => [
        zh ? '选文提问与翻译' : 'Selected text for questions and translation',
        if (uses.contains(AiExtra.context)) zh ? '上下文' : 'context',
        if (uses.contains(AiExtra.chapters)) zh ? '章节' : 'chapters',
        if (uses.contains(AiExtra.narration)) zh ? '在线朗读' : 'online narration',
        if (uses.contains(AiExtra.pdf)) zh ? '整份 PDF 上传' : 'full PDF uploads',
      ],
      AiData.notes => [
        zh ? '查找笔记' : 'Search notes',
        if (uses.contains(AiExtra.quotes)) zh ? '划线原文' : 'highlights',
        if (uses.contains(AiExtra.counts)) zh ? '笔记数量' : 'note counts',
      ],
      AiData.readingInfo => [
        zh ? '书名、作者、分组和标签' : 'Titles, authors, groups and tags',
        if (uses.contains(AiExtra.activity))
          zh ? '阅读记录与统计' : 'reading history and statistics',
      ],
      AiData.promptTemplate => [
        zh ? '仅发送你的要求和任务说明，不附带书库或聊天记录' : 'Only instructions and requirements, without books or chat history',
      ],
    };
    final summary = parts.join(zh ? '、' : ', ');
    if (!enabled && uses.isNotEmpty) {
      return zh ? '开启后允许$summary' : 'When enabled, allow $summary';
    }
    return summary;
  }

  void _toggle(bool value) {
    final prefs = Prefs();
    if (!identical(privacy, prefs.aiPrivacy) || prefs.savingPrivacy) return;
    if (data == AiData.promptTemplate) {
      save(prefs.savePromptGeneration(value));
      return;
    }
    final next = privacy.allowed;
    value ? next.add(data) : next.remove(data);
    save(prefs.saveAiPrivacy(next));
  }

  @override
  Widget build(BuildContext context) {
    final l = L10n.of(context);
    final zh = l.chinese;
    final theme = Theme.of(context);
    final s = ui.AnxTheme.of(context);
    final rule = privacy.rule(data);
    final library = data != AiData.promptTemplate;
    final enabled = library ? privacy.allows(data) : privacy.canGeneratePrompt;
    final label = library
        ? l.dataLabel(data)
        : (zh ? '提示词生成' : 'Prompt generation');
    final saving = Prefs().savingPrivacy;
    final summary = _summary(l, enabled, rule);
    final title = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: theme.textTheme.titleSmall?.copyWith(
            fontSize: 15,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 3),
        Text(
          summary,
          style: theme.textTheme.bodySmall?.copyWith(
            color: s.secondary,
            height: 1.45,
          ),
        ),
        if (library && rule.filtered && !expanded)
          Text(
            l.ruleSummary(rule),
            style: theme.textTheme.bodySmall?.copyWith(
              color: rule.empty && enabled
                  ? theme.colorScheme.error
                  : s.secondary,
            ),
          ),
      ],
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingFocus.mark(
          context,
          l.dataLabel(data),
          Row(
            children: [
              Expanded(
                child: Semantics(
                  button: library,
                  expanded: library ? expanded : null,
                  child: InkWell(
                    key: library
                        ? ValueKey('privacy-expand-${data.name}')
                        : null,
                    onTap: library ? onExpand : null,
                    child: Padding(
                      padding: const EdgeInsetsDirectional.fromSTEB(
                        16,
                        15,
                        10,
                        15,
                      ),
                      child: Row(
                        children: [
                          Container(
                            width: 34,
                            height: 34,
                            decoration: BoxDecoration(
                              color: s.ink
                                  ? s.panel
                                  : enabled
                                  ? s.tint(.10)
                                  : s.canvas,
                              borderRadius: s.corners(11),
                            ),
                            child: Center(
                              child: ui.AnxLineIcon(
                                _icon,
                                color: enabled ? s.accent : s.secondary,
                                size: 20,
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(child: title),
                          if (library) ...[
                            const SizedBox(width: 6),
                            AnimatedRotation(
                              turns: expanded ? .5 : 0,
                              duration: s.motion
                                  ? const Duration(milliseconds: 160)
                                  : Duration.zero,
                              child: ui.AnxLineIcon(
                                ui.AnxGlyph.down,
                                color: s.secondary,
                                size: 17,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsetsDirectional.only(start: 6, end: 16),
                child: ui.AnxSwitch(
                  key: ValueKey('privacy-${data.name}'),
                  label: label,
                  compact: true,
                  value: enabled,
                  onChanged: saving ? null : _toggle,
                ),
              ),
            ],
          ),
        ),
        if (library && expanded)
          _PrivacyDetails(
            data: data,
            privacy: privacy,
            loadBooks: loadBooks,
            save: save,
          ),
      ],
    );
  }
}

class _PrivacyDetails extends StatelessWidget {
  const _PrivacyDetails({
    required this.data,
    required this.privacy,
    required this.loadBooks,
    required this.save,
  });
  final AiData data;
  final AiPrivacy privacy;
  final Future<List<Book>> Function()? loadBooks;
  final _SavePrivacy save;

  @override
  Widget build(BuildContext context) {
    final l = L10n.of(context);
    final zh = l.chinese;
    final s = ui.AnxTheme.of(context);
    final prefs = Prefs();
    final rule = privacy.rule(data);
    final theme = Theme.of(context);
    final enabled = privacy.allows(data);
    return LayoutBuilder(
      builder: (context, box) {
        final inset = box.maxWidth < 440 ? 12.0 : 54.0;
        return Padding(
          padding: EdgeInsetsDirectional.fromSTEB(inset, 0, 12, 12),
          child: Material(
            color: s.ink ? s.panel : s.tint(.034),
            borderRadius: s.corners(12),
            clipBehavior: Clip.antiAlias,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SettingFocus.mark(
                  context,
                  l.bookListLabel(data),
                  ListTile(
                    key: ValueKey('privacy-rules-${data.name}'),
                    dense: true,
                    leading: ui.AnxLineIcon(
                      ui.AnxGlyph.shelf,
                      size: 20,
                      color: s.accent,
                    ),
                    minLeadingWidth: 20,
                    horizontalTitleGap: 12,
                    title: Text(
                      zh ? '适用图书' : 'Book access',
                      style: theme.textTheme.labelLarge,
                    ),
                    subtitle: Text(
                      l.ruleSummary(rule),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: rule.empty
                            ? theme.colorScheme.error
                            : s.secondary,
                      ),
                    ),
                    trailing: ui.AnxLineIcon(
                      Directionality.of(context) == TextDirection.rtl
                          ? ui.AnxGlyph.left
                          : ui.AnxGlyph.right,
                      size: 17,
                      color: s.secondary,
                    ),
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) =>
                            _BookAccessPage(data: data, loadBooks: loadBooks),
                      ),
                    ),
                  ),
                ),
                Divider(height: 1, indent: 14, endIndent: 14, color: s.line),
                Padding(
                  padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 12, 4),
                  child: Text(
                    enabled
                        ? (zh ? '额外允许' : 'Also allow')
                        : (zh
                              ? '额外用途，开启本类后生效'
                              : 'Extra uses take effect when this category is on'),
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: s.secondary,
                    ),
                  ),
                ),
                for (final use in AiExtra.values.where((e) => e.data == data))
                  SettingFocus.mark(
                    context,
                    l.extraLabel(use),
                    CheckboxListTile(
                      key: ValueKey('privacy-use-${use.name}'),
                      contentPadding: const EdgeInsetsDirectional.only(
                        start: 6,
                        end: 14,
                      ),
                      controlAffinity: ListTileControlAffinity.leading,
                      dense: true,
                      title: Text(
                        l.extraLabel(use),
                        style: theme.textTheme.bodyMedium,
                      ),
                      value: rule.uses.contains(use),
                      onChanged: prefs.savingPrivacy
                          ? null
                          : (on) {
                              if (!identical(privacy, prefs.aiPrivacy) ||
                                  prefs.savingPrivacy) {
                                return;
                              }
                              final uses = {...rule.uses};
                              on == true ? uses.add(use) : uses.remove(use);
                              save(
                                prefs.saveAiBookRule(
                                  data,
                                  rule.change(uses: uses),
                                ),
                              );
                            },
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _ToolPrivacyStatus extends StatelessWidget {
  const _ToolPrivacyStatus({required this.tools, required this.missing});
  final List<String> tools;
  final Set<AiToolBlock> missing;

  @override
  Widget build(BuildContext context) {
    final l = L10n.of(context);
    final theme = Theme.of(context);
    final ready = missing.isEmpty;
    final names = tools
        .map((id) => AiToolRegistry.displayNameForId(id, l10n: l))
        .join(l.chinese ? '、' : ', ');
    final count = missing.length;
    final status = ready
        ? (l.chinese ? '已满足隐私要求' : 'Privacy requirements met')
        : (l.chinese ? '还缺 $count 项' : '$count remaining');
    return Material(
      color: theme.colorScheme.surfaceContainerHigh,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Row(
          children: [
            Icon(
              ready ? Icons.check_circle_outline : Icons.lock_outline_rounded,
              size: 20,
              color: theme.colorScheme.primary,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '$names · $status',
                    key: const ValueKey('privacy-tool-status'),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall,
                  ),
                  if (!ready)
                    Text(
                      l.toolBlockMessage([missing.first]),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall,
                    ),
                ],
              ),
            ),
            if (ready)
              TextButton(
                key: const ValueKey('privacy-tool-return'),
                onPressed: () => Navigator.pop(context),
                child: Text(l.chinese ? '返回' : 'Back'),
              ),
          ],
        ),
      ),
    );
  }
}
