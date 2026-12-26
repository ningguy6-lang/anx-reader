import 'package:anx_reader_ui/anx_ui.dart' as ui;
import 'package:anx_reader/widgets/common/reader_sheet.dart';
import 'package:anx_reader/page/settings_page/sync.dart';
import 'package:anx_reader/service/vault/session.dart';
import 'package:flutter/material.dart';

Future<void> showSyncStatusBottomSheet(
  BuildContext context, {
  VaultSession? session,
}) async {
  final vault = session ?? VaultSession.device;
  await vault.initialize();
  if (!context.mounted) return;
  final settings = await showReaderSheet<bool>(
    context: context,
    initialHeight: MediaQuery.sizeOf(context).height < 520 ? .88 : .56,
    builder: (context) => ListenableBuilder(
      listenable: vault,
      builder: (context, _) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            vault.account == null
                ? '加密同步'
                : '${vault.account!.backend.label} 加密同步',
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 12),
          Text(
            vault.message.isNotEmpty
                ? vault.message
                : vault.unlocked
                ? '书架、封面、笔记和进度会一起同步。原书按需下载。'
                : vault.hasMaster
                ? '书库主密码已解锁。连接云存储后即可同步。'
                : vault.configured
                ? '请在同步设置中解锁书库并连接云存储。'
                : '已有云端书库请使用原加密密码。连接云存储后即可同步。',
          ),
        ],
      ),
    ),
    footerBuilder: (context) => ListenableBuilder(
      listenable: vault,
      builder: (context, _) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (vault.unlocked || vault.busy)
            FilledButton.icon(
              onPressed: vault.busy ? null : () => vault.synchronize(),
              icon: const ui.AnxLineIcon(ui.AnxGlyph.sync),
              label: Text(vault.busy ? '同步处理中…' : '立即同步'),
            ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('同步设置'),
          ),
        ],
      ),
    ),
  );
  if (settings == true && context.mounted) {
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => Scaffold(
          appBar: AppBar(title: const Text('同步设置')),
          body: SafeArea(child: SyncSetting(session: vault)),
        ),
      ),
    );
  }
}
