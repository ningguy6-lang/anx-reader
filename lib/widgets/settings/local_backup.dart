import 'package:anx_reader/service/library_files.dart';

import 'dart:io';

import 'package:anx_reader/dao/database.dart';
import 'package:anx_reader/service/backup/backup_archive.dart';
import 'package:anx_reader/service/backup/local_backup.dart';
import 'package:anx_reader/service/vault/key.dart';
import 'package:anx_reader/service/vault/session.dart';
import 'package:anx_reader/service/vault/transport.dart';
import 'package:anx_reader/utils/get_path/get_base_path.dart';
import 'package:anx_reader/utils/platform_utils.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_file_dialog/flutter_file_dialog.dart';
import 'package:path/path.dart' as p;

import 'library_security.dart';
import 'setting_focus.dart';
import 'vault_password.dart';

class LocalBackupPanel extends StatefulWidget {
  const LocalBackupPanel(this.session, {super.key});
  final VaultSession session;
  @override
  State<LocalBackupPanel> createState() => _LocalBackupPanelState();
}

class _LocalBackupPanelState extends State<LocalBackupPanel> {
  String status = '';
  bool active = false;

  Future<bool> _save(File file) async {
    final suffix = p.extension(file.path);
    final date = DateTime.now()
        .toIso8601String()
        .split('.')
        .first
        .replaceAll(':', '-');
    final name = 'AnxReader-$date$suffix';
    if (AnxPlatform.isMobile) {
      return await FlutterFileDialog.saveFile(
            params: SaveFileDialogParams(
              sourceFilePath: file.path,
              fileName: name,
              mimeTypesFilter: [
                suffix == '.zip'
                    ? 'application/zip'
                    : 'application/octet-stream',
              ],
            ),
          ) !=
          null;
    }
    final output = await FilePicker.platform.saveFile(fileName: name);
    if (output == null) return false;
    final destination = File(output);
    check(
      !p.isWithin(await getAnxDocumentsPath(), destination.absolute.path),
      '请将备份保存到应用数据目录以外',
    );
    if (AnxPlatform.isMacOS) {
      // A sandboxed NSSavePanel grant covers the selected file only.
      await file.copy(output);
      return true;
    }
    final temp = File('$output.${token()}.part');
    try {
      await file.copy(temp.path);
      await temp.rename(output);
      return true;
    } finally {
      if (await temp.exists()) await temp.delete();
    }
  }

  Future<void> _run(bool exporting) async {
    if (active || widget.session.busy) return;
    setState(() {
      active = true;
      status = exporting ? '正在整理本机书库…' : '正在读取并校验备份…';
    });
    var result = '';
    try {
      final session = widget.session;
      final service = LocalBackup(
        await DBHelper().database,
        await getAnxDocumentDir(),
      );
      if (!mounted) return;
      if (exporting) {
        final export = await session.withBackup(service.prepareExport);
        if (!mounted) return;
        final encrypt = await showDialog<bool>(
          context: context,
          builder: (_) => BackupExportDialog(info: export.info),
        );
        if (encrypt == null || !mounted) return;
        if (encrypt && !await requestLibraryKey(context, session)) return;
        if (!mounted) return;
        setState(() => status = '正在打包 ${export.info.books} 本书…');
        final ok = await session.withBackup(
          () => export.write(
            master: encrypt ? session.master : null,
            save: _save,
          ),
        );
        if (ok) result = '本地备份已导出';
      } else {
        final picked = await FilePicker.platform.pickFiles(
          type: FileType.any,
          withData: false,
        );
        if (picked == null || !mounted) return;
        final path = picked.files.single.path;
        check(path != null, '无法读取所选文件，请先保存到本机');
        final file = File(path!);
        Future<RestoreMode?> restore({
          String? password,
          bool useMaster = false,
        }) => session.withBackup(
          () => service.restore(
            file,
            password: password,
            master: useMaster ? session.master : null,
            choose: (preview) async {
              if (!mounted) return null;
              final choice = await chooseRestoreMode(context, preview);
              if (mounted && choice != null) setState(() => status = '正在导入书库…');
              return choice;
            },
          ),
        );
        RestoreMode? mode;
        if (!await encryptedBackup(file)) {
          mode = await restore();
        } else {
          var prompt = !session.hasMaster;
          if (!prompt) {
            try {
              mode = await restore(useMaster: true);
            } on VaultUnlockFailure {
              // A portable backup can predate the library or originate on a
              // device with a different authenticated salt. Don't rekey it.
              prompt = true;
            }
          }
          if (prompt) {
            if (!mounted) return;
            final answer = await showDialog<String>(
              context: context,
              builder: (_) => BackupPasswordDialog(retry: session.hasMaster),
            );
            if (answer == null || !mounted) return;
            mode = await restore(password: answer);
          }
        }
        if (mode != null) {
          result = mode == RestoreMode.merge ? '已合并到本机书库' : '本机书库已覆盖';
          LibraryFiles.instance.invalidate();
          session.onSynced?.call();
          session.schedule();
        }
      }
    } on VaultUnlockFailure catch (e) {
      result = exporting
          ? '导出备份时无法解锁本机书库。请重新解锁后重试。'
          : e.at('加密备份', '请核对导出时的密码和备份文件是否完整。').reason;
    } on VaultFailure catch (e) {
      result = e.reason;
    } on FileSystemException {
      result = '操作未完成，请检查文件权限和可用空间。';
    } catch (_) {
      result = exporting ? '导出失败，请检查书库文件和可用空间。' : '导入失败，请检查备份格式和文件完整性。';
    } finally {
      if (mounted) {
        setState(() {
          active = false;
          status = result;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      color: theme.colorScheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(18),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  Icons.folder_copy_outlined,
                  color: theme.colorScheme.primary,
                  size: 22,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text('本地备份', style: theme.textTheme.titleMedium),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text('离线迁移书库，无需连接云端。', style: theme.textTheme.bodySmall),
            const SizedBox(height: 8),
            Wrap(
              spacing: 10,
              runSpacing: 6,
              children: [
                for (final exporting in [false, true])
                  SettingFocus.mark(
                    context,
                    exporting ? '本地导出' : '本地导入',
                    FilledButton.tonalIcon(
                      icon: Icon(
                        exporting
                            ? Icons.file_upload_outlined
                            : Icons.file_download_outlined,
                        size: 19,
                      ),
                      label: Text(exporting ? '本地导出' : '本地导入'),
                      onPressed: widget.session.busy || active
                          ? null
                          : () => _run(exporting),
                    ),
                  ),
              ],
            ),
            if (active) const LinearProgressIndicator(),
            if (status.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(status),
              ),
          ],
        ),
      ),
    );
  }
}

String _summary(BackupInfo info) =>
    '${info.books} 本书  ·  ${info.notes} 条笔记  ·  ${info.folders} 个文件夹\n'
    '原书与封面约 ${(info.bytes / 1048576).toStringAsFixed(1)} MB'
    '${info.skipped == 0 ? '' : '\n未包含 ${info.skipped} 本缺少本地原书的书和它们的阅读记录。'}';

class BackupExportDialog extends StatefulWidget {
  const BackupExportDialog({super.key, required this.info});
  final BackupInfo info;
  @override
  State<BackupExportDialog> createState() => _BackupExportDialogState();
}

class _BackupExportDialogState extends State<BackupExportDialog> {
  bool encrypt = true;
  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: const Text('导出本地书库'),
    content: SizedBox(
      width: 410,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(_summary(widget.info)),
          const SizedBox(height: 10),
          const Text('包含封面、标签、进度、阅读时长和报告。不包含应用设置、服务凭据或密钥。'),
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            title: const Text('加密备份'),
            subtitle: Text(
              encrypt ? '使用书库主密码，换设备时也用它解锁。' : '普通 ZIP 不加密，拿到文件的人都能查看原书和笔记。',
              style: encrypt
                  ? null
                  : TextStyle(color: Theme.of(context).colorScheme.error),
            ),
            value: encrypt,
            onChanged: (v) => setState(() => encrypt = v),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, encrypt),
        child: Text(encrypt ? '加密导出' : '导出普通 ZIP'),
      ),
    ],
  );
}

/// Only for archives whose key is not available in the current session.
class BackupPasswordDialog extends StatefulWidget {
  const BackupPasswordDialog({super.key, this.retry = false});
  final bool retry;
  @override
  State<BackupPasswordDialog> createState() => _BackupPasswordDialogState();
}

class _BackupPasswordDialogState extends State<BackupPasswordDialog> {
  final form = GlobalKey<FormState>();
  final secret = TextEditingController();
  @override
  void dispose() {
    secret.dispose();
    super.dispose();
  }

  void _submit() {
    if (form.currentState!.validate()) Navigator.pop(context, secret.text);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: const Text('解锁本地备份'),
    content: SizedBox(
      width: 410,
      child: Form(
        key: form,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (widget.retry) const Text('无法自动解锁这份备份。'),
            const Text('请输入导出时的书库主密码。旧版备份请用当时设置的密码，仅用于本次导入。'),
            const SizedBox(height: 14),
            VaultPasswordField(
              controller: secret,
              label: '导出时的密码',
              last: true,
              autofocus: true,
              showRules: false,
              onSubmit: _submit,
            ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(onPressed: _submit, child: const Text('解锁')),
    ],
  );
}

Future<RestoreMode?> chooseRestoreMode(
  BuildContext context,
  RestorePreview preview,
) async {
  final choice = await showDialog<RestoreMode>(
    context: context,
    builder: (ctx) => AlertDialog(
      scrollable: true,
      title: const Text('导入到本机书库'),
      content: SizedBox(
        width: 410,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(_summary(preview.backup)),
            if (preview.legacy) const Text('已识别旧版 ZIP，仅导入书库数据。'),
            const SizedBox(height: 12),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.merge_rounded),
              title: const Text('合并导入'),
              subtitle: const Text('按内容去重，保留本机书名、进度和同位置批注。补齐缺少的书和笔记，同日时长取较大值。'),
              onTap: () => Navigator.pop(ctx, RestoreMode.merge),
            ),
            const Divider(),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.restore_rounded),
              title: const Text('覆盖导入'),
              subtitle: const Text('用备份替换本机书库。备份以外的书和阅读记录将从本机移除。'),
              onTap: () => Navigator.pop(ctx, RestoreMode.replace),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('取消'),
        ),
      ],
    ),
  );
  if (choice != RestoreMode.replace || !context.mounted) {
    return context.mounted ? choice : null;
  }
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      scrollable: true,
      title: const Text('确认覆盖本机书库？'),
      content: Text(
        '当前 ${preview.currentBooks} 本书将替换为备份中的 ${preview.backup.books} 本书，文件夹、标签、笔记、进度、时长和报告也会被替换。此操作无法撤销。\n\n建议先导出当前书库。此次操作不会删除云端副本，后续同步仍会合并云端数据。',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('取消'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: Theme.of(context).colorScheme.error,
            foregroundColor: Theme.of(context).colorScheme.onError,
          ),
          onPressed: () => Navigator.pop(ctx, true),
          child: const Text('确认覆盖'),
        ),
      ],
    ),
  );
  return confirmed == true ? choice : null;
}
