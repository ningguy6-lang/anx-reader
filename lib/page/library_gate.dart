import 'dart:io';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/service/local_library/protection.dart';
import 'package:anx_reader/service/vault/device_store.dart';
import 'package:anx_reader/service/vault/key.dart';
import 'package:anx_reader/service/vault/session.dart';
import 'package:anx_reader/utils/color_scheme.dart';
import 'package:anx_reader/widgets/settings/vault_password.dart';
import 'package:flutter/material.dart';

/// Before unlock there is no reader route, server, database or background job.
class LibraryGateApp extends StatelessWidget {
  const LibraryGateApp({
    super.key,
    required this.session,
    required this.onReady,
  });
  final VaultSession session;
  final Future<void> Function() onReady;
  @override
  Widget build(BuildContext context) => _Shell(
    child: LibraryGate(
      session: session,
      onReady: onReady,
      openDevice: Platform.isMacOS ? SystemDeviceStore.openSession : null,
    ),
  );
}

class LibraryOpenError extends StatelessWidget {
  const LibraryOpenError({super.key, required this.retry});
  final Future<void> Function() retry;
  @override
  Widget build(BuildContext context) => _Shell(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Icon(Icons.lock_outline, size: 36),
        const SizedBox(height: 16),
        Text('暂时无法打开书库', style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 12),
        const Text('请检查书库目录和密钥记录是否完整。为保留现有数据，应用没有新建空书库。'),
        const SizedBox(height: 24),
        FilledButton(onPressed: retry, child: const Text('重试')),
      ],
    ),
  );
}

class _Shell extends StatelessWidget {
  const _Shell({required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    localizationsDelegates: L10n.localizationsDelegates,
    supportedLocales: L10n.supportedLocales,
    locale: Prefs().locale,
    themeMode: Prefs().effectiveThemeMode,
    theme: colorSchema(Prefs(), context, Brightness.light),
    darkTheme: colorSchema(Prefs(), context, Brightness.dark),
    home: Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Card.filled(
                child: Padding(padding: const EdgeInsets.all(20), child: child),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

class LibraryGate extends StatefulWidget {
  const LibraryGate({
    super.key,
    required this.session,
    required this.onReady,
    this.openDevice,
  });
  final VaultSession session;
  final Future<void> Function() onReady;
  final Future<bool> Function()? openDevice;
  @override
  State<LibraryGate> createState() => _LibraryGateState();
}

class _LibraryGateState extends State<LibraryGate> {
  final _password = TextEditingController();
  final _form = GlobalKey<FormState>();
  bool _working = true, _remember = false, _canSave = true;
  String? _error;
  String _step = '正在检查本机密钥';
  int _done = 0, _total = 0;
  VaultSession get session => widget.session;
  LibraryProtection get library => session.library!;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _open(initial: true));
  }

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  void _progress(String label, int done, int total) {
    if (!mounted) return;
    setState(() {
      _step = label;
      _done = done;
      _total = total;
    });
  }

  Future<void> _open({bool initial = false, bool cancel = false}) async {
    if (!mounted || !initial && _working) return;
    if (!initial && !session.hasMaster && !_form.currentState!.validate()) {
      return;
    }
    setState(() {
      _working = true;
      _error = null;
    });
    try {
      if (initial) {
        _canSave = await widget.openDevice?.call() ?? true;
        await session.initialize();
        if (!mounted || !session.hasMaster) return;
      } else if (!session.hasMaster) {
        _progress('正在验证主密码', 0, 0);
        await session.unlockMaster(_password.text, save: _remember && _canSave);
        _password.clear();
      }
      if (cancel) await session.cancelLibraryChange();
      _progress('正在打开书库', 0, 0);
      if (library.requiresUnlock) {
        await library.open(session.master, status: _progress);
      }
      if (mounted) await widget.onReady();
    } on VaultUnlockFailure {
      _error = '主密码不正确或密钥记录已损坏，请核对后重试。';
      _password.selection = TextSelection(
        baseOffset: 0,
        extentOffset: _password.text.length,
      );
    } on FileSystemException {
      _error = '请检查磁盘剩余空间和读写权限，再继续。';
    } catch (_) {
      _error = '暂时无法完成书库校验。请保留现有文件，检查存储空间后重试。';
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final mode = library.mode;
    final ask = !session.hasMaster;
    return Form(
      key: _form,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: Icon(
              _working ? Icons.shield_outlined : Icons.lock_outline,
              color: theme.colorScheme.primary,
              size: 32,
            ),
          ),
          const SizedBox(height: 18),
          Text(
            _working
                ? _step
                : mode.pending
                ? (mode.target ? '加密本地书库' : '关闭本地书库加密')
                : '解锁书库',
            style: theme.textTheme.headlineSmall,
          ),
          const SizedBox(height: 10),
          if (_working) ...[
            if (mode.pending) const Text('请保持应用打开。中断后可重新启动，继续处理。'),
            const SizedBox(height: 16),
            LinearProgressIndicator(value: _total > 0 ? _done / _total : null),
            if (_total > 0) Text('$_done / $_total'),
          ] else ...[
            if (ask) ...[
              Text(
                mode.pending
                    ? '输入书库主密码以继续。应用会先校验副本，完成后再切换。'
                    : '输入书库主密码，离线也能阅读。',
              ),
              const SizedBox(height: 20),
              VaultPasswordField(
                controller: _password,
                label: '书库主密码',
                autofocus: true,
                last: true,
                showRules: false,
                onSubmit: _open,
                onEdit: () {
                  if (_error != null) setState(() => _error = null);
                },
              ),
              if (_canSave)
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  value: _remember,
                  onChanged: (v) => setState(() => _remember = v),
                  title: const Text('在此设备上记住密码'),
                  subtitle: const Text('下次启动时通过系统安全存储自动解锁。'),
                )
              else
                const Text('系统安全存储未授权，本次仅使用主密码解锁。'),
            ],
            if (_error != null)
              Semantics(
                liveRegion: true,
                child: Text(
                  _error!,
                  style: TextStyle(color: theme.colorScheme.error),
                ),
              ),
            const SizedBox(height: 20),
            FilledButton(
              style: FilledButton.styleFrom(minimumSize: const Size(64, 48)),
              onPressed: _open,
              child: Text(
                mode.pending
                    ? '继续处理'
                    : ask
                    ? '解锁书库'
                    : '重试',
              ),
            ),
            if (mode.pending && !mode.committing)
              TextButton(
                onPressed: () => _open(cancel: true),
                child: Text(mode.target ? '取消加密，保留原书库' : '取消变更，保留加密'),
              ),
          ],
        ],
      ),
    );
  }
}
