import 'package:anx_reader/widgets/settings/setting_focus.dart';
import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/service/vault/cloud_store.dart';
import 'package:anx_reader/service/sync/webdav_connection.dart';
import 'package:anx_reader/widgets/settings/vault_password.dart';
import 'package:anx_reader/widgets/settings/webdav_http.dart';
import 'package:anx_reader/widgets/settings/library_security.dart';
import 'package:anx_reader/widgets/settings/local_backup.dart';
import 'package:anx_reader/page/settings_page/cloud_history.dart';
import 'package:anx_reader/page/settings_page/legacy_import.dart';
import 'package:anx_reader/page/settings_page/backup_schedule.dart';
import 'package:anx_reader/service/vault/session.dart';
import 'package:anx_reader/service/vault/transport.dart';
import 'package:flutter/material.dart';

class SyncSetting extends StatefulWidget {
  const SyncSetting({super.key, this.session});
  final VaultSession? session;
  @override
  State<SyncSetting> createState() => _SyncSettingState();
}

class _SyncSettingState extends State<SyncSetting> {
  late final VaultSession session = widget.session ?? VaultSession.device;
  bool get busy => session.busy;

  @override
  void initState() {
    super.initState();
    session.initialize();
    session.addListener(_status);
  }

  void _status() {
    if (!mounted) return;
    if (!needsKey && (secret.text.isNotEmpty || confirmation.text.isNotEmpty)) {
      secret.clear();
      confirmation.clear();
      passwordGeneration++;
    }
    setState(() => message = '');
  }

  final _form = GlobalKey<FormState>();
  final url = TextEditingController(),
      user = TextEditingController(),
      bucket = TextEditingController(),
      region = TextEditingController(),
      prefix = TextEditingController(),
      sessionToken = TextEditingController(),
      password = TextEditingController(),
      secret = TextEditingController(),
      confirmation = TextEditingController();
  int passwordGeneration = 0;
  bool changing = false, pathStyle = true;
  bool? connecting;
  bool get needsKey => !session.hasMaster || session.needsPassword;
  bool get needsConfirmation => !session.configured;
  VaultBackend selected = VaultBackend.webdav;
  bool get configuring => changing || session.account == null;
  VaultBackend get backend => configuring ? selected : session.account!.backend;
  String message = '';

  @override
  void dispose() {
    session.removeListener(_status);
    for (final field in [
      url,
      user,
      bucket,
      region,
      prefix,
      sessionToken,
      password,
      secret,
      confirmation,
    ]) {
      field.dispose();
    }
    super.dispose();
  }

  void _clearSecrets() {
    password.clear();
    sessionToken.clear();
    secret.clear();
    confirmation.clear();
    passwordGeneration++;
  }

  void _select(VaultBackend value, {bool? change}) {
    _clearSecrets();
    for (final field in [url, user, bucket, prefix]) {
      field.clear();
    }
    region.text = value == VaultBackend.compatible ? 'us-east-1' : '';
    setState(() {
      pathStyle = true;
      message = '';
      selected = value;
      if (change != null) changing = change;
    });
  }

  Future<void> _run() async {
    if (busy) return;
    if (session.unlocked && !changing) {
      await session.synchronize();
      return;
    }
    if (needsKey && !(_form.currentState?.validate() ?? false)) return;
    try {
      final existing = configuring ? null : session.account;
      final VaultAccount target;
      String? credential;
      if (backend == VaultBackend.webdav) {
        target =
            existing ??
            VaultAccount.webdav(
              address: normalizeDavAddress(url.text),
              user: user.text.trim(),
            );
        check(
          target.address.isNotEmpty &&
              target.user.trim().isNotEmpty &&
              (existing != null || password.text.isNotEmpty),
          '请填写 WebDAV 地址、用户名和应用专用密码',
        );
        if (password.text.isNotEmpty) credential = password.text;
      } else {
        target =
            existing ??
            VaultAccount.cloud(
              backend: backend,
              endpoint: url.text,
              bucket: bucket.text,
              region: region.text,
              prefix: prefix.text,
              pathStyle: pathStyle,
            );
        if (backend.usesS3) {
          if (existing == null ||
              user.text.isNotEmpty ||
              password.text.isNotEmpty ||
              sessionToken.text.isNotEmpty) {
            credential = s3Credential(
              user.text.trim(),
              password.text.trim(),
              sessionToken.text.trim(),
            );
          }
        } else {
          check(
            existing != null || password.text.trim().isNotEmpty,
            '请填写容器 SAS 令牌',
          );
          if (password.text.trim().isNotEmpty) {
            credential = password.text.trim();
          }
        }
      }
      final ok = await session.synchronize(
        endpoint: target,
        appToken: credential,
        password: needsKey ? secret.text : null,
        confirmHttp: (origin) async =>
            mounted &&
            await confirmWebDavHttp(context, origin, importing: false),
      );
      if (mounted && ok) {
        connecting = false;
        _select(target.backend, change: false);
      }
    } on VaultFailure catch (e) {
      if (mounted) setState(() => message = e.reason);
    }
  }

  Future<void> _lock() async {
    connecting = false;
    _select(backend, change: false);
    await session.lock();
  }

  Widget field(
    TextEditingController controller,
    String label, {
    String? hint,
    String? helper,
    bool obscure = false,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: TextField(
      key: ObjectKey(controller),
      controller: controller,
      onChanged: (_) => setState(() {
        message = '';
      }),
      enabled: !busy,
      obscureText: obscure,
      autocorrect: false,
      smartDashesType: SmartDashesType.disabled,
      smartQuotesType: SmartQuotesType.disabled,
      enableSuggestions: false,
      enableIMEPersonalizedLearning: false,
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        helperText: helper,
        helperMaxLines: 3,
        border: const OutlineInputBorder(),
      ),
    ),
  );

  List<Widget> _connectionFields() {
    final azure = backend == VaultBackend.azure;
    final b2 = backend == VaultBackend.b2;
    final custom = backend == VaultBackend.compatible;
    final saved = configuring ? null : '留空沿用已保存的访问凭据';
    return [
      if (configuring) ...[
        SettingFocus.mark(
          context,
          '云存储服务',
          InputDecorator(
            decoration: const InputDecoration(
              labelText: '云存储服务',
              border: OutlineInputBorder(),
            ),
            child: DropdownButtonHideUnderline(
              child: DropdownButton<VaultBackend>(
                isExpanded: true,
                isDense: true,
                value: selected,
                items: [
                  for (final item in VaultBackend.values)
                    DropdownMenuItem(
                      value: item,
                      child: Text(item.label, overflow: TextOverflow.ellipsis),
                    ),
                ],
                onChanged: busy
                    ? null
                    : (value) {
                        if (value != null && value != selected) _select(value);
                      },
              ),
            ),
          ),
        ),
        const SizedBox(height: 16),
        if (backend == VaultBackend.webdav) ...[
          field(
            url,
            'WebDAV 地址',
            hint: '例如 $nutstoreRoot',
            helper: Uri.tryParse(url.text.trim())?.isScheme('http') == true
                ? 'HTTP 连接不加密，书库数据仍会在本机加密后上传。'
                : null,
          ),
          field(user, '用户名'),
        ] else ...[
          if (custom)
            field(url, 'S3 服务端点', hint: 'https://storage.example.com:9000'),
          if (azure) field(url, '存储账户名或 Blob 服务端点', hint: '例如 mybooks'),
          if (backend == VaultBackend.r2)
            field(url, 'Cloudflare 账户 ID', hint: '32 位账户 ID'),
          field(bucket, azure ? '容器名' : '存储桶名称', hint: '请先在云端创建'),
          if (!azure && backend != VaultBackend.r2)
            field(
              region,
              '区域（Region）',
              hint: b2 ? '例如 us-west-004' : '例如 us-east-1',
            ),
          field(prefix, '目录前缀（可选）', hint: '例如 个人/书库'),
          if (custom)
            SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              title: const Text('使用路径样式'),
              subtitle: Text(
                pathStyle ? '端点/存储桶，适用于 MinIO 等服务' : '存储桶.端点，适用于虚拟主机样式',
              ),
              value: pathStyle,
              onChanged: busy ? null : (v) => setState(() => pathStyle = v),
            ),
        ],
      ],
      if (backend.usesS3) ...[
        field(
          user,
          b2 ? '密钥 ID（keyID）' : 'Access Key ID',
          hint: saved,
          obscure: true,
        ),
        field(
          password,
          b2 ? '应用密钥（applicationKey）' : 'Secret Access Key',
          hint: saved,
          obscure: true,
        ),
        if (custom || backend == VaultBackend.s3)
          field(sessionToken, 'Session Token（临时凭据选填）', obscure: true),
      ] else if (azure)
        field(password, '容器 SAS 令牌', hint: saved ?? '仅粘贴问号后的参数', obscure: true)
      else
        field(password, 'WebDAV 密码', hint: saved ?? '请使用应用专用密码', obscure: true),
      if (backend != VaultBackend.webdav)
        const Padding(
          padding: EdgeInsets.only(bottom: 12),
          child: Text('请授予列举、读取和写入权限，并允许删除隔离测试对象。所有设备使用同一存储位置和目录前缀。'),
        ),
    ];
  }

  Widget _passwordField({required bool confirm}) => VaultPasswordField(
    key: ValueKey((passwordGeneration, confirm)),
    controller: confirm ? confirmation : secret,
    label: '书库主密码',
    last: !needsConfirmation,
    showRules: needsConfirmation,
    onSubmit: _run,
    match: confirm ? secret : null,
    enabled: !busy,
    onEdit: () {
      if (message.isNotEmpty) setState(() => message = '');
    },
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final focus = SettingFocus.of(context);
    final account = session.account;
    final open =
        changing ||
        session.paused && account != null ||
        account == null &&
            (connecting ?? const {'云存储服务', '立即同步', '更换存储或凭据'}.contains(focus));
    final connected = session.unlocked && !changing;
    final details =
        account != null ||
        open ||
        !Prefs().askBeforeRemovingLocalBook ||
        const {'云端同步时机', '云端版本历史', '自动同步', '删除本地文件前询问是否核验云端副本'}.contains(focus);
    Widget caption(String title) => Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(4, 22, 4, 10),
      child: Semantics(
        header: true,
        child: Text(title, style: theme.textTheme.titleMedium),
      ),
    );
    Widget group(List<Widget> items) => Card.filled(
      margin: EdgeInsets.zero,
      color: theme.colorScheme.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: items,
        ),
      ),
    );
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              LibrarySecurityPanel(session),
              caption('云端同步'),
              group([
                if (account == null)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.cloud_outlined),
                    title: Text(open ? '配置云存储' : '连接云存储'),
                    subtitle: const Text('同步书架、封面、笔记和阅读进度。原书按需下载。'),
                    trailing: Icon(
                      open ? Icons.expand_less : Icons.expand_more,
                    ),
                    onTap: busy
                        ? null
                        : () {
                            if (open) _clearSecrets();
                            setState(() => connecting = !open);
                          },
                  )
                else ...[
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(
                      session.paused
                          ? Icons.cloud_off_outlined
                          : Icons.cloud_done_outlined,
                    ),
                    title: Text(
                      account.backend == VaultBackend.webdav
                          ? account.user
                          : account.backend.label,
                    ),
                    subtitle: Text(
                      '${session.paused ? "已暂停" : "已连接"} · ${account.location}',
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  SettingFocus.mark(
                    context,
                    focus == '云存储服务' && !changing ? '云存储服务' : '更换存储或凭据',
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: TextButton.icon(
                        onPressed: busy
                            ? null
                            : () => _select(account.backend, change: !changing),
                        icon: Icon(changing ? Icons.close : Icons.swap_horiz),
                        label: Text(changing ? '取消切换' : '更换存储或凭据'),
                      ),
                    ),
                  ),
                  if (changing)
                    const Text('验证通过后会与新位置合并。旧云端数据不会自动迁移或删除。请先下载仅在旧云端的原书。'),
                ],
                if (open) ...[
                  const SizedBox(height: 14),
                  ..._connectionFields(),
                  if (needsKey) ...[
                    const SizedBox(height: 6),
                    Text(
                      session.configured
                          ? '请用同一个书库主密码验证此连接。'
                          : '已有云端书库请用原加密密码。首次同步成功后，此密码也用于本地加密和备份。',
                    ),
                    const SizedBox(height: 14),
                    Form(
                      key: _form,
                      child: Column(
                        children: [
                          _passwordField(confirm: false),
                          if (needsConfirmation) ...[
                            const SizedBox(height: 8),
                            _passwordField(confirm: true),
                          ],
                        ],
                      ),
                    ),
                  ] else
                    const ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.key_outlined),
                      title: Text('使用已解锁的书库主密码'),
                      subtitle: Text('网盘登录凭据仅用于连接服务。'),
                    ),
                ],
                if (connected || open)
                  Padding(
                    padding: const EdgeInsets.only(top: 8, bottom: 8),
                    child: SettingFocus.mark(
                      context,
                      '立即同步',
                      FilledButton(
                        style: FilledButton.styleFrom(
                          minimumSize: const Size(64, 48),
                        ),
                        onPressed: busy ? null : _run,
                        child: Text(
                          busy
                              ? (session.managingBackup ? '备份操作中…' : '正在处理…')
                              : changing
                              ? '验证并切换存储'
                              : '立即同步',
                        ),
                      ),
                    ),
                  ),
                if (busy && !session.managingBackup)
                  const LinearProgressIndicator(),
                if (message.isNotEmpty || session.message.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Semantics(
                      liveRegion: true,
                      child: SelectableText(
                        message.isEmpty ? session.message : message,
                      ),
                    ),
                  ),
                if (details && !changing) ...[
                  const Divider(),
                  SettingFocus.mark(
                    context,
                    '自动同步',
                    SwitchListTile.adaptive(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('自动同步'),
                      value: session.auto,
                      subtitle: !connected ? const Text('连接并解锁后生效。') : null,
                      onChanged: busy ? null : session.setAuto,
                    ),
                  ),
                  BackupTimingTile(session, local: false),
                  SettingFocus.mark(
                    context,
                    '云端版本历史',
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.history_rounded),
                      title: const Text('云端版本历史'),
                      subtitle: Text(
                        connected ? '管理保留规则，找回误删的书和笔记。' : '连接并解锁后可找回历史版本。',
                      ),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: busy || !connected
                          ? null
                          : () => Navigator.of(context).push(
                              MaterialPageRoute(
                                builder: (_) => CloudHistoryPage(session),
                              ),
                            ),
                    ),
                  ),
                  SettingFocus.mark(
                    context,
                    '删除本地文件前询问是否核验云端副本',
                    SwitchListTile.adaptive(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('删除本地文件前询问是否核验云端副本'),
                      subtitle: const Text('关闭后仍需确认删除，但不会访问网盘核验原书。'),
                      value: Prefs().askBeforeRemovingLocalBook,
                      onChanged: (value) async {
                        await Prefs().setAskBeforeRemovingLocalBook(value);
                        if (mounted) setState(() {});
                      },
                    ),
                  ),
                ],
                if ((account != null && session.canClear ||
                        focus == '锁定并清除本机保存的密钥' ||
                        !session.hasMaster && session.canClear) &&
                    !changing)
                  SettingFocus.mark(
                    context,
                    '锁定并清除本机保存的密钥',
                    TextButton.icon(
                      onPressed: busy || !session.canClear ? null : _lock,
                      icon: const Icon(Icons.lock_outline),
                      label: Text(
                        session.library?.requiresUnlock == true
                            ? '断开云端并忘记密码'
                            : '锁定并清除本机保存的密钥',
                      ),
                    ),
                  ),
              ]),
              caption('备份与恢复'),
              LocalBackupPanel(session),
              const SizedBox(height: 8),
              group([
                BackupTimingTile(session, local: true),
                const Divider(height: 1),
                SettingFocus.mark(
                  context,
                  originalImportTitle,
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.cloud_download_outlined),
                    title: const Text(originalImportTitle),
                    subtitle: const Text('从原版 WebDAV 选择书籍和笔记，合并到本机'),
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onTap: busy
                        ? null
                        : () => Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (_) => LegacyImportPage(session),
                            ),
                          ),
                  ),
                ),
              ]),
              const SizedBox(height: 16),
              Text(
                '加密不改变已导出的文件、旧备份和网盘回收站中的数据。请将书库主密码保存在安全的地方，遗忘后无法找回。',
                style: theme.textTheme.bodySmall,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
