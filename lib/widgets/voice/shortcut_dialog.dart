import 'dart:async';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/service/voice/shortcut.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class VoiceShortcutDialog extends StatefulWidget {
  const VoiceShortcutDialog({super.key, required this.current});
  final VoiceShortcut current;

  @override
  State<VoiceShortcutDialog> createState() => _VoiceShortcutDialogState();
}

class _VoiceShortcutDialogState extends State<VoiceShortcutDialog> {
  final _mac = defaultTargetPlatform == TargetPlatform.macOS;
  VoiceShortcut? _candidate;
  String? _error;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addEarlyKeyEventHandler(_onKey);
    if (_mac) {
      VoiceShortcut.binding.setMethodCallHandler((call) async {
        if (call.method == 'key' && call.arguments is String && mounted) {
          _record(call.arguments as String);
        }
      });
      unawaited(_capture(true));
    }
  }

  Future<void> _capture(bool enabled) async {
    try {
      await VoiceShortcut.binding.invokeMethod<void>('capture', enabled);
    } on MissingPluginException {
      // Hosts without an AppKit menu deliver key events to Flutter directly.
    } on PlatformException {
      if (enabled && mounted) setState(() => _error = '无法录入系统菜单快捷键，请重试。');
    }
  }

  @override
  void dispose() {
    FocusManager.instance.removeEarlyKeyEventHandler(_onKey);
    if (_mac) {
      VoiceShortcut.binding.setMethodCallHandler(null);
      unawaited(_capture(false));
    }
    super.dispose();
  }

  KeyEventResult _onKey(KeyEvent event) {
    if (ModalRoute.of(context)?.isCurrent != true || event.synthesized) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.tab ||
        key == LogicalKeyboardKey.escape ||
        key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.space) {
      return KeyEventResult.ignored;
    }
    if (event is KeyDownEvent &&
        key.synonyms.isEmpty &&
        key != LogicalKeyboardKey.fn) {
      _record(VoiceShortcut.fromKeyboard(key));
    }
    return KeyEventResult.handled;
  }

  void _record(String code) {
    if (_saving || ModalRoute.of(context)?.isCurrent != true) return;
    setState(() {
      try {
        _candidate = VoiceShortcut.parse(code);
        _error = null;
      } on FormatException catch (e) {
        _candidate = null;
        _error = e.message;
      }
    });
  }

  Future<void> _save() async {
    final next = _candidate;
    if (_saving || next == null) return;
    setState(() => _saving = true);
    try {
      await Prefs().saveVoiceShortcut(next);
      if (mounted) Navigator.pop(context, true);
    } catch (_) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = '快捷键保存失败，请重试。';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final current = widget.current.label;
    return PopScope(
      canPop: !_saving,
      child: AlertDialog(
        scrollable: true,
        title: const Text('设置语音助手快捷键'),
        content: SizedBox(
          width: 370,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('当前快捷键  $current', style: theme.textTheme.bodyMedium),
              const SizedBox(height: 16),
              Container(
                alignment: Alignment.center,
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 20,
                ),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(12),
                  color: theme.colorScheme.surfaceContainerHighest,
                  border: Border.all(
                    color: _error == null
                        ? theme.colorScheme.primary
                        : theme.colorScheme.error,
                  ),
                ),
                child: Semantics(
                  liveRegion: true,
                  child: Text(
                    _candidate?.label ?? '请按下新的快捷键',
                    style: theme.textTheme.titleMedium,
                    textAlign: TextAlign.center,
                  ),
                ),
              ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    _error!,
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
                ),
              const SizedBox(height: 12),
              Text(
                _mac
                    ? '按住 ⌘、⌥ 或 ⌃，再按字母或数字，可加 ⇧。也可使用 F1 至 F12。'
                    : '按住 Ctrl 或 Alt，再按字母或数字，可加 Shift。也可使用 F1 至 F12。',
              ),
              const SizedBox(height: 8),
              Text(
                '仅在阅读器内生效。如果按键被其他软件占用，请换一组。',
                style: theme.textTheme.bodySmall,
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: _saving
                ? null
                : () => _record(VoiceShortcut.standard!.code),
            child: const Text('恢复默认'),
          ),
          TextButton(
            onPressed: _saving ? null : () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed:
                _saving ||
                    _candidate == null ||
                    _candidate!.code == widget.current.code
                ? null
                : _save,
            child: const Text('保存'),
          ),
        ],
      ),
    );
  }
}
