part of 'ai_privacy.dart';

typedef _SavePrivacy = Future<void> Function(Future<bool> operation);

class _PrivacyOverview extends StatelessWidget {
  const _PrivacyOverview({required this.privacy, required this.save});
  final AiPrivacy privacy;
  final _SavePrivacy save;

  Future<void> _confirmAll(BuildContext context) async {
    final l = L10n.of(context);
    final zh = l.chinese;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        scrollable: true,
        title: Text(zh ? '开启全部 AI 隐私权限？' : 'Enable all AI permissions?'),
        content: SizedBox(
          width: 440,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                zh ? '使用相应功能时，所选服务可以收到以下数据。已批准的工具和自动功能也可使用这些权限。' : 'Your selected services can receive the following data when used, including through existing tool approvals and automatic features.',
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
              const SizedBox(height: 16),
              Text(
                zh ? '保留白名单和黑名单，不会自动批准工具。设置仅在本机生效。' : 'Book lists stay in place. No new tools are approved. Applies to this device only.',
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            key: const ValueKey('privacy-cancel-all'),
            onPressed: () => Navigator.pop(dialog, false),
            child: Text(l.commonCancel),
          ),
          FilledButton(
            key: const ValueKey('privacy-confirm-all'),
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(zh ? '确认全部开启' : 'Enable all'),
          ),
        ],
      ),
    );
    if (confirmed == true && context.mounted && Prefs().aiPrivacy == privacy) {
      await save(Prefs().saveAllAiSwitches(true));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = L10n.of(context);
    final zh = l.chinese;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final off =
        privacy.allowed.isEmpty &&
        AiData.values.every((d) => privacy.rule(d).uses.isEmpty);
    final saving = Prefs().savingPrivacy;
    return Card.filled(
      margin: const EdgeInsets.fromLTRB(10, 12, 10, 6),
      color: colors.primaryContainer,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  privacy.allowed.isEmpty
                      ? Icons.lock_outline
                      : Icons.privacy_tip_outlined,
                  color: colors.onPrimaryContainer,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    l.privacySummary(privacy),
                    style: theme.textTheme.titleMedium?.copyWith(
                      color: colors.onPrimaryContainer,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              zh ? '总开关控制整类数据，扩展权限可单独选择。全部关闭会清除勾选，保留图书名单。设置仅在本机生效，已发送的内容无法撤回。' : 'Each main switch controls a category. Choose extra uses separately. Turning all off clears selections but keeps book lists. Settings are local. Sent data cannot be recalled.',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colors.onPrimaryContainer,
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 10,
              runSpacing: 6,
              children: [
                FilledButton.icon(
                  key: const ValueKey('privacy-allow-all'),
                  onPressed: saving || privacy.allSwitchesOn
                      ? null
                      : () => _confirmAll(context),
                  icon: const Icon(Icons.done_all_rounded, size: 18),
                  label: Text(zh ? '全部开启' : 'Turn all on'),
                ),
                OutlinedButton.icon(
                  key: const ValueKey('privacy-deny-all'),
                  onPressed: saving || off
                      ? null
                      : () => save(Prefs().saveAllAiSwitches(false)),
                  icon: const Icon(Icons.lock_outline, size: 18),
                  label: Text(zh ? '全部关闭' : 'Turn all off'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _PrivacyCategory extends StatelessWidget {
  const _PrivacyCategory({
    required this.data,
    required this.privacy,
    required this.save,
    this.loadBooks,
  });

  final AiData data;
  final AiPrivacy privacy;
  final _SavePrivacy save;
  final Future<List<Book>> Function()? loadBooks;

  @override
  Widget build(BuildContext context) {
    final l = L10n.of(context);
    final zh = l.chinese;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final prefs = Prefs();
    final saving = prefs.savingPrivacy;
    final rule = privacy.rule(data);
    final enabled = privacy.allows(data);
    final extras = AiExtra.values.where((use) => use.data == data);
    final counts = '${rule.uses.length}/${extras.length}';
    return Card.filled(
      margin: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      color: colors.surfaceContainerLowest,
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SettingFocus.mark(
            context,
            l.dataLabel(data),
            SwitchListTile.adaptive(
              key: ValueKey('privacy-${data.name}'),
              title: Text(
                l.dataLabel(data),
                style: theme.textTheme.titleMedium,
              ),
              subtitle: Text(l.dataDescription(data)),
              value: enabled,
              onChanged: saving
                  ? null
                  : (value) {
                      final next = privacy.allowed;
                      value ? next.add(data) : next.remove(data);
                      save(prefs.saveAiPrivacy(next));
                    },
            ),
          ),
          const Divider(height: 1, indent: 16, endIndent: 16),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: Text(
              [
                zh ? '扩展权限 · 已选 $counts' : 'Additional permissions · $counts',
                if (!enabled)
                  zh ? '总开关关闭，仅保存选择' : 'Saved but inactive while off',
              ].join('  ·  '),
              style: theme.textTheme.labelMedium?.copyWith(
                color: enabled ? colors.primary : colors.onSurfaceVariant,
              ),
            ),
          ),
          for (final use in extras)
            SettingFocus.mark(
              context,
              l.extraLabel(use),
              SwitchListTile.adaptive(
                key: ValueKey('privacy-use-${use.name}'),
                title: Text(
                  l.extraLabel(use),
                  style: theme.textTheme.bodyMedium,
                ),
                contentPadding: const EdgeInsetsDirectional.only(
                  start: 24,
                  end: 16,
                ),
                dense: true,
                value: rule.uses.contains(use),
                onChanged: saving
                    ? null
                    : (on) {
                        final uses = {...rule.uses};
                        on ? uses.add(use) : uses.remove(use);
                        save(
                          prefs.saveAiBookRule(data, rule.change(uses: uses)),
                        );
                      },
              ),
            ),
          const Divider(height: 1, indent: 16, endIndent: 16),
          SettingFocus.mark(
            context,
            l.bookListLabel(data),
            ListTile(
              key: ValueKey('privacy-rules-${data.name}'),
              leading: const Icon(Icons.menu_book_outlined, size: 22),
              title: Text(
                zh ? '图书白名单与黑名单' : 'Book allowlist and blocklist',
                style: theme.textTheme.bodyMedium,
              ),
              subtitle: Text(
                l.ruleSummary(rule),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: rule.empty ? colors.error : colors.onSurfaceVariant,
                ),
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) =>
                      _BookAccessPage(data: data, loadBooks: loadBooks),
                ),
              ),
            ),
          ),
        ],
      ),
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
