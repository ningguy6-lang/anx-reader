import 'package:anx_reader/service/vault/session.dart';
import 'package:anx_reader/service/vault/transport.dart';
import 'package:anx_reader/service/vault/vault.dart';
import 'package:flutter/material.dart';

class CloudHistoryPage extends StatefulWidget {
  const CloudHistoryPage(this.session, {super.key});
  final VaultSession session;
  @override
  State<CloudHistoryPage> createState() => _CloudHistoryPageState();
}

class _CloudHistoryPageState extends State<CloudHistoryPage> {
  CloudHistory? data;
  BackupRetention draft = defaultRetention;
  String busy = '', message = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _run(String label, Future<void> Function() task) async {
    if (busy.isNotEmpty) return;
    setState(() {
      busy = label;
      message = '';
    });
    try {
      await task();
    } on VaultFailure catch (e) {
      message = e.reason;
    } catch (_) {
      message = '操作未完成，请检查网络后重试。';
    } finally {
      if (mounted) setState(() => busy = '');
    }
  }

  Future<void> _refresh() async {
    final updated = await widget.session.versions();
    data = updated;
    draft = updated.retention;
  }

  Future<void> _load() => _run('读取加密版本目录…', _refresh);

  Future<void> _save() async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('更新保留规则？'),
        content: const Text(
          '此规则对连接同一保险库的设备生效。超出范围的版本将从恢复列表移除，不会删除当前书库或清理底层密文。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('保存规则'),
          ),
        ],
      ),
    );
    if (!mounted || yes != true) return;
    await _run('更新保留规则…', () async {
      await widget.session.setRetention(draft);
      await _refresh();
      message = '已更新云端保留规则';
    });
  }

  Future<void> _recover(CloudVersion point) => _run('正在比对本机和云端…', () async {
    final count = await widget.session.recoverVersion(point.id, (items) async {
      if (!mounted) return null;
      final chosen = await showDialog<Set<String>>(
        context: context,
        builder: (_) => RecoveryDialog(items),
      );
      if (!mounted) return null;
      if (chosen != null) setState(() => busy = '正在下载并校验所选内容…');
      return chosen;
    });
    if (!mounted || count < 0) return;
    final note = count == 0
        ? '本机没有可补回的缺失项。已有内容及冲突版本均保留。'
        : '已补回 $count 项记录。下次同步会提交恢复结果。';
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(note)));
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final enabled = busy.isEmpty;
    final history = data;
    final days = draft.mode == RetentionMode.days;
    return PopScope(
      canPop: enabled,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('云端版本历史'),
          actions: [
            IconButton(
              onPressed: enabled ? _load : null,
              tooltip: '刷新',
              icon: const Icon(Icons.refresh_rounded),
            ),
          ],
        ),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (!enabled) ...[
                    const LinearProgressIndicator(),
                    Padding(
                      padding: const EdgeInsets.all(12),
                      child: Text(busy),
                    ),
                  ],
                  if (message.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.all(14),
                      child: Text(message),
                    ),
                  if (history != null)
                    Expanded(
                      child: ListView.builder(
                        padding: const EdgeInsets.fromLTRB(16, 10, 16, 22),
                        itemCount: history.versions.length + 1,
                        itemBuilder: (ctx, i) {
                          if (i == 0) {
                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Card.filled(
                                  margin: EdgeInsets.zero,
                                  child: Padding(
                                    padding: const EdgeInsets.all(16),
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.stretch,
                                      children: [
                                        Text(
                                          '保留历史版本',
                                          style: theme.textTheme.titleMedium,
                                        ),
                                        const SizedBox(height: 12),
                                        SegmentedButton<RetentionMode>(
                                          segments: const [
                                            ButtonSegment(
                                              value: RetentionMode.count,
                                              label: Text('按次数'),
                                            ),
                                            ButtonSegment(
                                              value: RetentionMode.days,
                                              label: Text('按时间'),
                                            ),
                                          ],
                                          selected: {draft.mode},
                                          onSelectionChanged: !enabled
                                              ? null
                                              : (v) => setState(() {
                                                  final mode = v.single;
                                                  draft =
                                                      mode ==
                                                          history.retention.mode
                                                      ? history.retention
                                                      : (
                                                          mode: mode,
                                                          value:
                                                              mode ==
                                                                  RetentionMode
                                                                      .days
                                                              ? 30
                                                              : 10,
                                                        );
                                                }),
                                        ),
                                        const SizedBox(height: 10),
                                        Wrap(
                                          spacing: 8,
                                          runSpacing: 3,
                                          children: [
                                            for (final n
                                                in days
                                                    ? retentionDays
                                                    : retentionCounts)
                                              ChoiceChip(
                                                label: Text(
                                                  days ? '$n 天' : '$n 次',
                                                ),
                                                selected: draft.value == n,
                                                onSelected: !enabled
                                                    ? null
                                                    : (_) => setState(
                                                        () => draft = (
                                                          mode: draft.mode,
                                                          value: n,
                                                        ),
                                                      ),
                                              ),
                                          ],
                                        ),
                                        const SizedBox(height: 8),
                                        Text(
                                          '${days ? '保留最近 ${draft.value} 天内的版本' : '保留最近 ${draft.value} 个历史版本'}，不含当前版本。没有变更时不新增，删除前另存。可在「云端同步时机」调整连续阅读的留档频率。',
                                          style: theme.textTheme.bodySmall,
                                        ),
                                        if (draft != history.retention)
                                          Padding(
                                            padding: const EdgeInsets.only(
                                              top: 12,
                                            ),
                                            child: FilledButton(
                                              onPressed: enabled ? _save : null,
                                              child: const Text('保存规则'),
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 20),
                                Text(
                                  '选择版本找回缺失内容',
                                  style: theme.textTheme.titleMedium,
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  '只补回缺少的书和记录，保留本机已有内容。版本共用加密原书，无法修复网盘中已丢失的密文。',
                                  style: theme.textTheme.bodySmall,
                                ),
                                if (history.versions.isEmpty)
                                  const Padding(
                                    padding: EdgeInsets.all(24),
                                    child: Text('暂无可恢复的版本'),
                                  ),
                                const SizedBox(height: 10),
                              ],
                            );
                          }
                          final item = history.versions[i - 1];
                          final current = item.reason == RestoreReason.current;
                          final title = switch (item.reason) {
                            RestoreReason.deletion => '删除前',
                            RestoreReason.reading => '阅读进度变更前',
                            RestoreReason.change => '书库变更前',
                            RestoreReason.current => '当前云端',
                          };
                          final time = item.at.millisecondsSinceEpoch == 0
                              ? ''
                              : item.at.toLocal().toString().split('.').first;
                          return ListTile(
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 4,
                            ),
                            leading: CircleAvatar(
                              child: Icon(
                                current
                                    ? Icons.cloud_outlined
                                    : item.reason == RestoreReason.deletion
                                    ? Icons.delete_outline_rounded
                                    : Icons.history_rounded,
                              ),
                            ),
                            title: Text(title),
                            subtitle: Text(
                              '${time.isEmpty ? '' : '$time\n'}${item.books} 本书  ·  ${item.notes} 条笔记',
                            ),
                            trailing: const Icon(Icons.chevron_right_rounded),
                            onTap: !enabled ? null : () => _recover(item),
                          );
                        },
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class RecoveryDialog extends StatefulWidget {
  const RecoveryDialog(this.items, {super.key});
  final List<MissingBook> items;
  @override
  State<RecoveryDialog> createState() => _RecoveryDialogState();
}

class _RecoveryDialogState extends State<RecoveryDialog> {
  late final selected = <String>{
    if (widget.items.length == 1) widget.items.single.hash,
  };
  String query = '';
  @override
  Widget build(BuildContext context) {
    final shown = widget.items
        .where((item) => item.title.toLowerCase().contains(query))
        .toList();
    final bytes = widget.items
        .where((e) => selected.contains(e.hash))
        .fold<int>(0, (sum, e) => sum + e.bytes);
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 470, maxHeight: 550),
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('找回缺失内容', style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 8),
              Text(
                '仅补回勾选的内容。下次同步将提交恢复结果。',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              if (widget.items.length > 4)
                TextField(
                  decoration: const InputDecoration(
                    hintText: '搜索书名',
                    prefixIcon: Icon(Icons.search),
                  ),
                  onChanged: (v) =>
                      setState(() => query = v.trim().toLowerCase()),
                ),
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: shown.length,
                  itemBuilder: (_, i) {
                    final item = shown[i];
                    return CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(item.title),
                      subtitle: Text(
                        '${item.original ? '含原书 · ' : ''}${item.notes} 条笔记 · 共 ${item.records} 项',
                      ),
                      value: selected.contains(item.hash),
                      onChanged: (v) => setState(() {
                        if (v == true) {
                          selected.add(item.hash);
                        } else {
                          selected.remove(item.hash);
                        }
                      }),
                    );
                  },
                ),
              ),
              Text(
                '已选 ${selected.length} 本 · 约 ${(bytes / 1048576).toStringAsFixed(1)} MB',
              ),
              const SizedBox(height: 8),
              OverflowBar(
                alignment: MainAxisAlignment.end,
                spacing: 8,
                children: [
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('取消'),
                  ),
                  FilledButton(
                    onPressed: selected.isEmpty
                        ? null
                        : () => Navigator.pop(context, selected),
                    child: const Text('确认恢复'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
