import 'package:anx_reader/widgets/settings/setting_focus.dart';
import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/service/vault/cloud_store.dart';
import 'package:anx_reader/service/vault/key.dart';
import 'package:anx_reader/service/vault/session.dart';
import 'package:anx_reader/service/vault/transport.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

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
    if (mounted) setState(() => message = '');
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
  bool visible = false, confirmVisible = false;
  bool changing = false, pathStyle = true;
  VaultBackend selected = VaultBackend.webdav;
  bool get configuring => changing || session.account == null;
  VaultBackend get backend => configuring ? selected : session.account!.backend;
  String message = '';
  String? secretEditError, confirmationEditError;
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
    secretEditError = confirmationEditError = null;
    visible = confirmVisible = false;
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
    if (!_form.currentState!.validate()) return;
    try {
      final existing = configuring ? null : session.account;
      final VaultAccount target;
      String? credential;
      if (backend == VaultBackend.webdav) {
        target =
            existing ??
            VaultAccount.webdav(address: url.text.trim(), user: user.text);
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
        password: secret.text,
      );
      if (mounted && ok) _select(target.backend, change: false);
    } on VaultFailure catch (e) {
      if (mounted) setState(() => message = e.reason);
    }
  }

  Future<void> _lock() async {
    _select(backend, change: false);
    await session.lock();
  }

  Widget field(
    TextEditingController controller,
    String label, {
    String? hint,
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
          field(url, 'WebDAV 地址', hint: 'https://…'),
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

  Widget _passwordField({required bool confirm}) {
    final show = confirm ? confirmVisible : visible;
    final label = confirm ? '确认加密密码' : '加密密码';
    return TextFormField(
      controller: confirm ? confirmation : secret,
      enabled: !busy,
      obscureText: !show,
      autocorrect: false,
      enableSuggestions: false,
      enableIMEPersonalizedLearning: false,
      smartDashesType: SmartDashesType.disabled,
      smartQuotesType: SmartQuotesType.disabled,
      textInputAction: confirm ? TextInputAction.done : TextInputAction.next,
      keyboardType: TextInputType.visiblePassword,
      inputFormatters: [
        TextInputFormatter.withFunction((oldValue, newValue) {
          final error = passwordEditError(newValue.text);
          if (error != (confirm ? confirmationEditError : secretEditError)) {
            setState(() {
              message = '';
              if (confirm) {
                confirmationEditError = error;
              } else {
                secretEditError = error;
              }
            });
          }
          return error == null ? newValue : oldValue;
        }),
      ],
      forceErrorText: confirm ? confirmationEditError : secretEditError,
      maxLength: maxPasswordLength,
      maxLengthEnforcement: MaxLengthEnforcement.none,
      autovalidateMode: AutovalidateMode.onUserInteraction,
      validator: (input) {
        final value = input ?? '';
        if (!confirm) return passwordError(value);
        if (value.isEmpty) return '请再次输入加密密码';
        if (value != secret.text) {
          return '两次输入的加密密码不一致';
        }
        return null;
      },
      onChanged: (_) {
        if (message.isNotEmpty) setState(() => message = '');
      },
      decoration: InputDecoration(
        labelText: label,
        helperText: confirm ? null : '12 到 128 位，仅限英文字母、数字和英文半角符号，不含空格',
        helperMaxLines: 2,
        errorMaxLines: 2,
        border: const OutlineInputBorder(),
        suffixIcon: IconButton(
          tooltip: show ? '隐藏$label' : '显示$label',
          onPressed: busy
              ? null
              : () => setState(() {
                  if (confirm) {
                    confirmVisible = !confirmVisible;
                  } else {
                    visible = !visible;
                  }
                }),
          icon: Icon(
            show ? Icons.visibility_off_outlined : Icons.visibility_outlined,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    padding: const EdgeInsets.all(18),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('加密同步', style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 8),
        const Text('先同步书架、封面、笔记、阅读进度和时长，打开书籍时再下载原书。所有设备使用相同的加密密码。'),
        const SizedBox(height: 20),
        if (session.account case final account?) ...[
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(
              session.paused
                  ? Icons.lock_outline
                  : Icons.verified_user_outlined,
            ),
            title: Text(
              account.backend == VaultBackend.webdav
                  ? account.user
                  : account.backend.label,
            ),
            subtitle: Text(
              account.backend == VaultBackend.webdav
                  ? 'WebDAV · ${account.location}'
                  : account.location,
            ),
          ),
          if (changing) ...[
            const Text(
              '新连接验证成功前仍使用上面的存储。切换后本机书库会与新位置合并，旧云端数据不会自动迁移或删除。请先下载仅在旧云端的原书。',
            ),
            const SizedBox(height: 12),
          ],
          SettingFocus.mark(
            context,
            !changing && SettingFocus.of(context) == '云存储服务'
                ? '云存储服务'
                : session.unlocked &&
                      !changing &&
                      SettingFocus.of(context) == '加密密码'
                ? '加密密码'
                : '更换存储或凭据',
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
          const SizedBox(height: 12),
        ],
        if (!session.unlocked || changing) ...[
          ..._connectionFields(),
          const SizedBox(height: 8),
          SettingFocus.mark(
            context,
            '加密密码',
            Form(
              key: _form,
              child: Column(
                children: [
                  _passwordField(confirm: false),
                  const SizedBox(height: 12),
                  _passwordField(confirm: true),
                ],
              ),
            ),
          ),
          const Text('请单独保存加密密码，忘记后无法找回。'),
        ],
        const SizedBox(height: 12),
        if (!changing) ...[
          SettingFocus.mark(
            context,
            '在此设备上记住密码',
            SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              title: const Text('在此设备上记住密码'),
              subtitle: Text(
                session.remember
                    ? '系统安全存储仅保存派生密钥和加密的访问凭据。'
                    : '仅本次运行有效，退出应用后需重新输入。',
              ),
              value: session.remember,
              onChanged: busy ? null : session.setRemember,
            ),
          ),
          SettingFocus.mark(
            context,
            '自动同步',
            SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              title: const Text('自动同步'),
              subtitle: Text(
                session.paused ? '已暂停，请重新验证凭据。' : '启动、回到前台和结束阅读时同步。',
              ),
              value: session.auto,
              onChanged: busy ? null : session.setAuto,
            ),
          ),
        ],
        const SizedBox(height: 20),
        SettingFocus.mark(
          context,
          '立即同步',
          FilledButton(
            onPressed: busy ? null : _run,
            child: Text(
              busy
                  ? '正在同步…'
                  : changing
                  ? '验证并切换存储'
                  : '立即同步',
            ),
          ),
        ),
        if (busy) const LinearProgressIndicator(),
        if (message.isNotEmpty || session.message.isNotEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: SelectableText(message.isEmpty ? session.message : message),
          ),
        if (session.canClear && !changing)
          SettingFocus.mark(
            context,
            '锁定并清除本机保存的密钥',
            TextButton.icon(
              onPressed: busy ? null : _lock,
              icon: const Icon(Icons.lock_outline),
              label: const Text('锁定并清除本机保存的密钥'),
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
        const SizedBox(height: 16),
        Text(
          '请使用专用的 HTTPS 目录或存储桶。同步不会清除旧备份、历史版本或回收站中的明文。AI 请求需单独授权。',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ],
    ),
  );
}
