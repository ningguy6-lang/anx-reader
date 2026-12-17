import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/service/vault/key.dart';
import 'package:anx_reader/service/vault/session.dart';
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
      password = TextEditingController(),
      secret = TextEditingController(),
      confirmation = TextEditingController();
  bool visible = false, confirmVisible = false;
  String message = '';
  String? secretEditError, confirmationEditError;
  @override
  void dispose() {
    session.removeListener(_status);
    for (final field in [url, user, password, secret, confirmation]) {
      field.dispose();
    }
    super.dispose();
  }

  void _clearSecrets() {
    password.clear();
    secret.clear();
    confirmation.clear();
    secretEditError = confirmationEditError = null;
    visible = confirmVisible = false;
  }

  Future<void> _run() async {
    if (busy) return;
    if (session.unlocked) {
      await session.synchronize();
      return;
    }
    if (!_form.currentState!.validate()) return;
    final existing = session.account;
    final target = existing ?? (address: url.text.trim(), user: user.text);
    if (target.address.isEmpty ||
        target.user.trim().isEmpty ||
        (existing == null && password.text.isEmpty)) {
      setState(() => message = '请填写 WebDAV 地址、用户名和应用专用密码');
      return;
    }
    final appToken = password.text;
    final input = secret.text;
    _clearSecrets();
    await session.synchronize(
      endpoint: target,
      appToken: appToken.isEmpty ? null : appToken,
      password: input,
    );
  }

  Future<void> _lock() async {
    _clearSecrets();
    url.clear();
    user.clear();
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
      controller: controller,
      onChanged: (_) => setState(() {
        message = '';
      }),
      enabled: !busy,
      obscureText: obscure,
      autocorrect: false,
      enableSuggestions: false,
      enableIMEPersonalizedLearning: false,
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        border: const OutlineInputBorder(),
      ),
    ),
  );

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
        Text('WebDAV 加密同步', style: Theme.of(context).textTheme.titleLarge),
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
            title: Text(account.user),
            subtitle: Text(account.address),
          ),
        ] else ...[
          field(url, 'WebDAV 地址', hint: 'https://…'),
          field(user, '用户名'),
        ],
        if (!session.unlocked) ...[
          field(
            password,
            'WebDAV 密码',
            hint: session.account == null ? '请使用应用专用密码' : '留空沿用已保存的应用凭据',
            obscure: true,
          ),
          const SizedBox(height: 8),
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
          const Text('请单独保存加密密码，忘记后无法找回。WebDAV 请使用可撤销的应用专用密码。'),
        ],
        const SizedBox(height: 12),
        SwitchListTile.adaptive(
          contentPadding: EdgeInsets.zero,
          title: const Text('在此设备上记住密码'),
          subtitle: Text(
            session.remember
                ? '系统安全存储仅保存派生密钥和加密的 WebDAV 应用凭据。'
                : '仅本次运行有效，退出应用后需重新输入。',
          ),
          value: session.remember,
          onChanged: busy ? null : session.setRemember,
        ),
        SwitchListTile.adaptive(
          contentPadding: EdgeInsets.zero,
          title: const Text('自动同步'),
          subtitle: Text(session.paused ? '已暂停，请重新验证凭据。' : '启动、回到前台和结束阅读时同步。'),
          value: session.auto,
          onChanged: busy ? null : session.setAuto,
        ),
        const SizedBox(height: 20),
        FilledButton(
          onPressed: busy ? null : _run,
          child: Text(busy ? '正在同步…' : '立即同步'),
        ),
        if (busy) const LinearProgressIndicator(),
        if (session.canClear)
          TextButton.icon(
            onPressed: busy ? null : _lock,
            icon: const Icon(Icons.lock_outline),
            label: const Text('锁定并清除本机保存的密钥'),
          ),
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
        if (message.isNotEmpty || session.message.isNotEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: SelectableText(message.isEmpty ? session.message : message),
          ),
        const SizedBox(height: 16),
        Text(
          '请使用专用 HTTPS 目录。同步不会清除旧备份、历史版本或回收站中的明文。AI 请求需单独授权。',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ],
    ),
  );
}
