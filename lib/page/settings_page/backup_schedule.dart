import 'package:anx_reader/service/backup/local_backup.dart';
import 'package:anx_reader/service/vault/session.dart';
import 'package:anx_reader/service/vault/transport.dart';
import 'package:anx_reader/widgets/settings/library_security.dart';
import 'package:anx_reader/widgets/settings/local_backup.dart';
import 'package:anx_reader/widgets/settings/setting_focus.dart';
import 'package:flutter/material.dart';

const _triggers = {
  BackupTrigger.startup: '启动应用时',
  BackupTrigger.foreground: '回到前台时',
  BackupTrigger.openBook: '打开书籍时',
  BackupTrigger.closeBook: '结束阅读时',
};

String _period(int minutes) => switch (minutes) {
  1440 => '1 天',
  _ when minutes >= 60 => '${minutes ~/ 60} 小时',
  _ => '$minutes 分钟',
};

String _delay(int minutes) => switch (minutes) {
  -1 => '不触发',
  0 => '立即',
  _ => '${_period(minutes)}后',
};

String timingSummary(BackupTiming value) {
  if (!value.enabled) return '已关闭';
  if (!value.hasTrigger) return '仅手动';
  return [
    if (value.delay >= 0)
      value.delay == 0 ? '变动后立即' : '变动 ${_period(value.delay)}后',
    if (value.interval > 0) '每 ${_period(value.interval)}',
    for (final e in _triggers.entries)
      if (value.triggers.contains(e.key)) e.value,
  ].join(' · ');
}

String _date(DateTime time) => time.toLocal().toString().substring(0, 16);

class BackupTimingTile extends StatelessWidget {
  const BackupTimingTile(this.session, {required this.local, super.key});
  final VaultSession session;
  final bool local;
  @override
  Widget build(BuildContext context) {
    final schedule = local ? session.localSchedule : session.cloudSchedule;
    final label = local ? '本地自动备份' : '云端同步时机';
    return SettingFocus.mark(
      context,
      label,
      ListTile(
        contentPadding: EdgeInsets.zero,
        leading: Icon(local ? Icons.history_rounded : Icons.schedule_rounded),
        title: Text(label),
        subtitle: Text(
          local && !schedule.timing.enabled
              ? '已关闭 · 设置备份时间或找回本机版本'
              : local && session.library != null && !session.hasMaster
              ? '已暂停 · 解锁书库后继续'
              : timingSummary(schedule.timing),
        ),
        trailing: const Icon(Icons.chevron_right_rounded),
        onTap: session.busy
            ? null
            : () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => BackupSchedulePage(session, local: local),
                ),
              ),
      ),
    );
  }
}

class BackupSchedulePage extends StatelessWidget {
  const BackupSchedulePage(this.session, {required this.local, super.key});
  final VaultSession session;
  final bool local;
  String get title => local ? '本地自动备份' : '云端同步时机';

  bool get _locked => local && session.library != null && !session.hasMaster;

  Future<bool> _ready(BuildContext context) async =>
      !_locked || await requestLibraryKey(context, session);

  Future<void> _history(BuildContext context) async {
    if (!await _ready(context) || !context.mounted) return;
    String message = '';
    try {
      await session.withBackup(() async {
        final points = await session.localHistory.list();
        if (!context.mounted) return;
        if (points.isEmpty) {
          message = '还没有本地版本。可开启自动备份，或点「立即备份」。';
          return;
        }
        final id = await showModalBottomSheet<String>(
          context: context,
          showDragHandle: true,
          isScrollControlled: true,
          useSafeArea: true,
          builder: (ctx) => ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(ctx).height * .72,
            ),
            child: SafeArea(
              child: ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(18, 0, 18, 18),
                children: [
                  Text('本地版本', style: Theme.of(ctx).textTheme.titleLarge),
                  const SizedBox(height: 6),
                  const Text('选择后先校验文件，再决定合并或覆盖。'),
                  const SizedBox(height: 12),
                  for (final point in points)
                    ListTile(
                      title: Text(_date(point.at)),
                      contentPadding: EdgeInsets.zero,
                      subtitle: Text(
                        '${point.info.books} 本书 · ${point.info.notes} 条笔记'
                        '${point.info.skipped == 0 ? '' : ' · 跳过 ${point.info.skipped} 本未下载的书'}',
                      ),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: () => Navigator.pop(ctx, point.id),
                    ),
                ],
              ),
            ),
          ),
        );
        if (id == null || !context.mounted) return;
        final mode = await session.localHistory.restore(id, (preview) async {
          if (!context.mounted) return null;
          return chooseRestoreMode(context, preview);
        });
        if (mode != null) {
          message = mode == RestoreMode.merge ? '已合并到本机书库' : '本机书库已覆盖';
          session.onSynced?.call();
          session.schedule();
        }
      });
    } on VaultFailure catch (e) {
      message = e.reason;
    } catch (_) {
      message = '暂时无法读取备份，请检查设备安全存储和可用空间。';
    }
    if (context.mounted && message.isNotEmpty) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: session,
    builder: (context, _) {
      final schedule = local ? session.localSchedule : session.cloudSchedule;
      final current = schedule.timing;
      final theme = Theme.of(context);
      final enabled = !session.busy;
      final accent = theme.colorScheme.primary;
      void edit(BackupTiming value) {
        session.configureTiming(local: local, timing: value);
      }

      Widget section(String name, List<Widget> children) => Padding(
        padding: const EdgeInsets.only(top: 22),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(name, style: theme.textTheme.titleMedium),
            const SizedBox(height: 8),
            Card.filled(
              margin: EdgeInsets.zero,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 8,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: children,
                ),
              ),
            ),
          ],
        ),
      );
      Widget choose(
        String label,
        int value,
        List<int> options,
        String Function(int) text,
        ValueChanged<int> select,
      ) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: DropdownButtonFormField<int>(
          key: ValueKey('$label-$value'),
          initialValue: value,
          isExpanded: true,
          decoration: InputDecoration(
            labelText: label,
            border: const OutlineInputBorder(),
          ),
          items: [
            for (final n in options)
              DropdownMenuItem(value: n, child: Text(text(n))),
          ],
          onChanged: !enabled
              ? null
              : (v) {
                  if (v != null) select(v);
                },
        ),
      );
      final last = schedule.lastSuccess;
      final next = schedule.next;
      return Scaffold(
        appBar: AppBar(title: Text(title)),
        body: SafeArea(
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 660),
              child: ListView(
                key: PageStorageKey('backup-timing-$local'),
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 32),
                children: [
                  Card(
                    color: theme.colorScheme.primaryContainer,
                    margin: EdgeInsets.zero,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          SwitchListTile.adaptive(
                            contentPadding: EdgeInsets.zero,
                            title: Text(
                              local ? '自动备份到本机' : '自动同步',
                              style: theme.textTheme.titleMedium,
                            ),
                            onChanged: enabled
                                ? (v) async {
                                    if (v && !await _ready(context)) return;
                                    if (context.mounted) {
                                      edit(current.copyWith(enabled: v));
                                    }
                                  }
                                : null,
                            value: current.enabled,
                          ),
                          Text(timingSummary(current)),
                          if (current.enabled && !current.hasTrigger)
                            const Text('还没有选择触发条件，请在下方选择。'),
                          if (!local && !session.unlocked)
                            const Text('连接并解锁云端书库后生效。'),
                          if (_locked && current.enabled)
                            TextButton.icon(
                              onPressed: enabled ? () => _ready(context) : null,
                              icon: const Icon(Icons.lock_open_rounded),
                              label: const Text('解锁书库以恢复自动备份'),
                            ),
                          if (last != null)
                            Text(
                              '上次成功检查  ${_date(last)}',
                              style: theme.textTheme.bodySmall,
                            ),
                          if (next != null)
                            Text(
                              '下次计划检查  ${_date(next)}',
                              style: theme.textTheme.bodySmall,
                            ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    local
                        ? '开启后先备份一次。书库主密码保护本机版本，解锁后自动备份已下载的书和相关记录。未变动的原书和封面会复用已有副本。换机请使用本地导出。'
                        : '书库有变化时才上传。启动或回到前台时也可以检查其他设备的新进度。关闭自动同步后仍可手动同步。',
                    style: theme.textTheme.bodySmall,
                  ),
                  if (local) ...[
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 10,
                      runSpacing: 6,
                      children: [
                        FilledButton.tonalIcon(
                          onPressed: enabled
                              ? () async {
                                  if (await _ready(context) &&
                                      context.mounted) {
                                    await session.backupNow();
                                  }
                                }
                              : null,
                          icon: const Icon(Icons.save_outlined, size: 19),
                          label: const Text('立即备份'),
                        ),
                        OutlinedButton.icon(
                          onPressed: enabled ? () => _history(context) : null,
                          icon: const Icon(Icons.restore_rounded, size: 19),
                          label: const Text('查看本地版本'),
                        ),
                      ],
                    ),
                    if (session.backupMessage.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Text(
                          session.backupMessage,
                          style: TextStyle(color: accent),
                        ),
                      ),
                  ],
                  if (session.busy) const LinearProgressIndicator(),
                  section('时间安排', [
                    choose(
                      '数据变动后',
                      current.delay,
                      changeDelays,
                      _delay,
                      (v) => edit(current.copyWith(delay: v)),
                    ),
                    Text(
                      '翻页、修改笔记或调整书库后，从第一次变动开始计时，后续变动一起处理。',
                      style: theme.textTheme.bodySmall,
                    ),
                    const SizedBox(height: 12),
                    choose(
                      '定期检查',
                      current.interval,
                      checkIntervals,
                      (v) => v == 0 ? '关闭' : '每 ${_period(v)}',
                      (v) => edit(current.copyWith(interval: v)),
                    ),
                    Text(
                      '应用运行时检查。系统暂停运行期间到期的任务，回到前台后补做。没有变化不新增版本。',
                      style: theme.textTheme.bodySmall,
                    ),
                    const SizedBox(height: 6),
                  ]),
                  section('也在这些时候检查', [
                    for (final item in _triggers.entries)
                      SwitchListTile.adaptive(
                        contentPadding: EdgeInsets.zero,
                        title: Text(item.value),
                        value: current.triggers.contains(item.key),
                        onChanged: !enabled
                            ? null
                            : (v) {
                                final next = {...current.triggers};
                                if (v) {
                                  next.add(item.key);
                                } else {
                                  next.remove(item.key);
                                }
                                edit(current.copyWith(triggers: next));
                              },
                      ),
                  ]),
                  if (local)
                    section('版本保留', [
                      choose(
                        '保留最近的本地版本',
                        current.keep,
                        localVersionCounts,
                        (v) => '$v 个版本',
                        (v) => edit(current.copyWith(keep: v)),
                      ),
                      Text(
                        '备份成功后清理超出数量的旧版本。关闭自动备份会保留已有版本。',
                        style: theme.textTheme.bodySmall,
                      ),
                    ])
                  else
                    section('云端版本历史', [
                      choose(
                        '连续阅读时保留进度版本',
                        current.readingMinutes,
                        readingIntervals,
                        (v) => v == 0 ? '每次同步有变化时' : '每 ${_period(v)} 最多一次',
                        (v) => edit(current.copyWith(readingMinutes: v)),
                      ),
                      Text(
                        '这只影响本机生成阅读恢复点的频率。最新进度仍按上面的时间同步，删除书或笔记前另外留存。',
                        style: theme.textTheme.bodySmall,
                      ),
                    ]),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );
}
