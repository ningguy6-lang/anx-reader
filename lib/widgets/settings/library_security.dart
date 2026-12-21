import 'package:anx_reader/service/local_library/protection.dart';
import 'package:anx_reader/service/vault/key.dart';
import 'package:anx_reader/service/vault/session.dart';
import 'package:anx_reader/service/vault/transport.dart';
import 'package:flutter/material.dart';

import 'setting_focus.dart';
import 'vault_password.dart';

/// All entry points use the same create/unlock flow. Never return the password
/// to the calling widget or leave it in the cloud account form.
Future<bool> requestLibraryKey(
  BuildContext context,
  VaultSession session, {
  bool? protect,
  bool? remember,
}) async {
  if (session.hasMaster && protect == null && remember == null) return true;
  if (session.busy) return false;
  return await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (_) =>
            _KeyDialog(session, protect: protect, remember: remember),
      ) ??
      false;
}

class _KeyDialog extends StatefulWidget {
  const _KeyDialog(this.session, {this.protect, this.remember});
  final VaultSession session;
  final bool? protect, remember;
  @override
  State<_KeyDialog> createState() => _KeyDialogState();
}

class _KeyDialogState extends State<_KeyDialog> {
  final _form = GlobalKey<FormState>();
  final _password = TextEditingController(), _confirm = TextEditingController();
  late final bool create = !widget.session.configured;
  late bool remember = widget.remember ?? widget.session.remember;
  bool _working = false;
  String? _error;

  @override
  void dispose() {
    _password.dispose();
    _confirm.dispose();
    super.dispose();
  }

  void _edited() {
    if (_error != null) setState(() => _error = null);
  }

  Future<void> _submit() async {
    if (_working || !_form.currentState!.validate()) return;
    setState(() {
      _working = true;
      _error = null;
    });
    try {
      await widget.session.unlockMaster(
        _password.text,
        save: remember,
        protect: widget.protect,
      );
      if (mounted) Navigator.pop(context, true);
    } on VaultUnlockFailure {
      _error = '主密码不正确，请核对后重试。';
    } on VaultFailure catch (e) {
      _error = e.reason;
    } catch (_) {
      _error = '暂时无法保存设置，请检查本机存储和权限后重试。';
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final change = widget.protect;
    final title = switch (change) {
      true => '加密本地书库',
      false => '关闭本地书库加密',
      null => create ? '设置书库主密码' : '解锁书库',
    };
    return PopScope(
      canPop: !_working,
      child: AlertDialog(
        scrollable: true,
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
        title: Text(title),
        content: SizedBox(
          width: 410,
          child: Form(
            key: _form,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (change != null) ...[
                  Text(
                    change
                        ? '下次启动时加密本机原书、封面和数据库。以后打开书库需要主密码。'
                        : '下次启动时本机原书、封面和数据库将恢复为明文。云端和备份仍然加密。',
                  ),
                  const SizedBox(height: 8),
                  const Text('迁移需额外预留约一份书库的空间。启动前可撤销。'),
                  const SizedBox(height: 12),
                ],
                if (create) ...[
                  const Text('已有云端书库请沿用原加密密码。新书库请设置一个主密码并妥善保存，遗忘后无法找回。'),
                  const SizedBox(height: 12),
                ] else if (change == null) ...[
                  const Text('使用书库主密码解锁同步和备份。'),
                  const SizedBox(height: 12),
                ],
                VaultPasswordField(
                  controller: _password,
                  label: '书库主密码',
                  last: !create,
                  autofocus: true,
                  showRules: create,
                  enabled: !_working,
                  onSubmit: _submit,
                  onEdit: _edited,
                ),
                if (create) ...[
                  const SizedBox(height: 10),
                  VaultPasswordField(
                    controller: _confirm,
                    match: _password,
                    label: '书库主密码',
                    enabled: !_working,
                    onSubmit: _submit,
                    onEdit: _edited,
                  ),
                ],
                if (!widget.session.hasMaster && widget.session.canRemember)
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('在此设备上记住密码'),
                    subtitle: const Text('使用系统安全存储自动解锁，仅建议在个人设备上开启。'),
                    value: remember,
                    onChanged: _working
                        ? null
                        : (v) => setState(() => remember = v),
                  ),
                if (_error != null)
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      _error!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ),
                if (_working) const LinearProgressIndicator(),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: _working ? null : () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: _working ? null : _submit,
            child: Text(switch (change) {
              true => '下次启动加密',
              false => '下次启动解密',
              null => create ? '设置主密码' : '解锁',
            }),
          ),
        ],
      ),
    );
  }
}

class LibrarySecurityPanel extends StatelessWidget {
  const LibrarySecurityPanel(this.session, {super.key});
  final VaultSession session;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final local = session.library;
    final mode = local?.mode ?? LibraryMode.plain;
    final unlocked = session.hasMaster;
    final busy = session.busy;
    final focused = SettingFocus.of(context);
    final state = unlocked
        ? '已解锁'
        : session.configured
        ? '已锁定'
        : '未设置';
    final masterLabel = focused == '加密密码' ? '加密密码' : '书库主密码';
    return Card.filled(
      margin: EdgeInsets.zero,
      color: colors.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SettingFocus.mark(
              context,
              masterLabel,
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Icon(
                          unlocked
                              ? Icons.lock_open_rounded
                              : Icons.lock_outline_rounded,
                          color: colors.primary,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            '书库主密码',
                            style: theme.textTheme.titleMedium,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          state,
                          style: theme.textTheme.labelLarge?.copyWith(
                            color: colors.primary,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(
                      unlocked
                          ? '本地加密、云端同步和加密备份共用这个密码。'
                          : session.configured
                          ? '解锁后可使用云端同步和加密备份。'
                          : '一个密码用于本地加密、云端同步和备份。已有云端书库请用原加密密码。',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                    if (!unlocked && local != null) ...[
                      const SizedBox(height: 14),
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: FilledButton.icon(
                          onPressed: busy
                              ? null
                              : () => requestLibraryKey(context, session),
                          icon: const Icon(Icons.key_outlined, size: 20),
                          label: Text(session.configured ? '解锁书库' : '设置主密码'),
                        ),
                      ),
                    ],
                    if (unlocked &&
                        session.account == null &&
                        local != null &&
                        !local.requiresUnlock)
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: TextButton.icon(
                          onPressed: busy ? null : session.lock,
                          icon: const Icon(Icons.lock_outline),
                          label: Text(session.remember ? '锁定并忘记密码' : '锁定主密码'),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            const Divider(height: 12),
            SettingFocus.mark(
              context,
              '本地书库加密',
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                title: const Text('本地书库加密'),
                subtitle: Text(
                  mode.pending
                      ? mode.target
                            ? '已安排加密，当前文件仍为明文。'
                            : '已安排解密，当前书库仍受保护。'
                      : mode.target
                      ? '原书、封面和数据库已加密。'
                      : '关闭时，本机原书、封面和数据库以明文保存。',
                ),
                value: mode.target,
                onChanged: busy || local == null || mode.pending
                    ? null
                    : (v) => requestLibraryKey(context, session, protect: v),
              ),
            ),
            if (mode.pending)
              Container(
                decoration: BoxDecoration(
                  color: colors.secondaryContainer,
                  borderRadius: BorderRadius.circular(12),
                ),
                padding: const EdgeInsetsDirectional.only(start: 12, end: 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        '退出并重新打开后生效',
                        style: TextStyle(color: colors.onSecondaryContainer),
                      ),
                    ),
                    TextButton(
                      onPressed: busy
                          ? null
                          : () async {
                              try {
                                await session.cancelLibraryChange();
                              } catch (_) {
                                if (context.mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    const SnackBar(
                                      content: Text('撤销失败，请检查存储权限。'),
                                    ),
                                  );
                                }
                              }
                            },
                      child: const Text('撤销'),
                    ),
                  ],
                ),
              ),
            SettingFocus.mark(
              context,
              '在此设备上记住密码',
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                title: const Text('在此设备上记住密码'),
                subtitle: Text(
                  !session.canRemember
                      ? '本次未授权系统安全存储。重新打开应用并授权后可开启。'
                      : session.remember
                      ? '下次启动时自动解锁书库，并恢复已保存的网盘连接。关闭后会清除本机保存的凭据。'
                      : '退出后需重新输入主密码。连接网盘时也需重新填写登录凭据。',
                ),
                value: session.remember,
                onChanged: busy || !session.canRemember
                    ? null
                    : (v) async {
                        if (v && !unlocked && local != null) {
                          await requestLibraryKey(
                            context,
                            session,
                            remember: true,
                          );
                        } else {
                          await session.setRemember(v);
                        }
                      },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
