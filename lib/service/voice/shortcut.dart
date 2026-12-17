import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// A portable description shared by Flutter, the Mac application menu and GTK.
/// Persist the key names, not localized labels or platform-specific scan codes.
class VoiceShortcut {
  const VoiceShortcut._(this.code);

  static const binding = MethodChannel('anx/voice/binding');
  static const macDefault = VoiceShortcut._('meta+shift+k');
  static const pcDefault = VoiceShortcut._('control+shift+k');
  static VoiceShortcut? get standard => switch (defaultTargetPlatform) {
    TargetPlatform.macOS => macDefault,
    TargetPlatform.windows || TargetPlatform.linux => pcDefault,
    _ => null,
  };

  final String code;

  static final _supported = RegExp(r'^(?:[A-Z0-9]|F[1-9]|F1[0-2])$');
  static final _keys = <String, LogicalKeyboardKey>{
    for (final key in LogicalKeyboardKey.knownLogicalKeys)
      if (_supported.hasMatch(key.keyLabel)) key.keyLabel.toLowerCase(): key,
  };
  static const _modifiers = ['meta', 'control', 'alt', 'shift'];
  static const _macLabels = {
    'meta': '⌘',
    'control': '⌃',
    'alt': '⌥',
    'shift': '⇧',
  };
  static const _pcLabels = {'control': 'Ctrl', 'alt': 'Alt', 'shift': 'Shift'};
  static const _editing = {'a', 'c', 'v', 'x', 'y', 'z', 's', 'f', 'w'};

  String get label {
    final mac = defaultTargetPlatform == TargetPlatform.macOS;
    final names = mac ? _macLabels : _pcLabels;
    return code
        .split('+')
        .map((s) => names[s] ?? s.toUpperCase())
        .join(mac ? ' ' : ' + ');
  }

  SingleActivator get activator {
    final parts = code.split('+');
    return SingleActivator(
      _keys[parts.last]!,
      meta: parts.contains('meta'),
      control: parts.contains('control'),
      alt: parts.contains('alt'),
      shift: parts.contains('shift'),
      includeRepeats: false,
    );
  }

  static String fromKeyboard(LogicalKeyboardKey key) {
    final kb = HardwareKeyboard.instance;
    return [
      if (kb.isMetaPressed) 'meta',
      if (kb.isControlPressed) 'control',
      if (kb.isAltPressed) 'alt',
      if (kb.isShiftPressed) 'shift',
      key.keyLabel.toLowerCase(),
    ].join('+');
  }

  static VoiceShortcut parse(String code) {
    final parts = code.split('+');
    final key = parts.removeLast();
    final mac = defaultTargetPlatform == TargetPlatform.macOS;
    if (!_keys.containsKey(key) ||
        !listEquals(parts, _modifiers.where(parts.contains).toList())) {
      throw const FormatException('请使用字母、数字或 F1 至 F12。');
    }
    if (!mac && parts.contains('meta')) {
      throw const FormatException('请改用 Ctrl 或 Alt 组合键。');
    }
    if (key.length == 1 && !parts.any((m) => m != 'shift')) {
      throw FormatException(mac ? '请同时按住 ⌘、⌥ 或 ⌃。' : '请同时按住 Ctrl 或 Alt。');
    }
    if ((parts.length == 1 &&
            parts.first == (mac ? 'meta' : 'control') &&
            _editing.contains(key)) ||
        (mac &&
            const {
              'meta+q',
              'meta+h',
              'meta+m',
              'meta+shift+z',
              'meta+control+f',
              'meta+alt+h',
              'meta+g',
              'meta+shift+g',
              'meta+e',
              'meta+j',
              'meta+alt+f',
              'meta+alt+shift+v',
            }.contains(code)) ||
        (!mac &&
            const {'control+f4', 'alt+f4', 'control+shift+z'}.contains(code))) {
      throw const FormatException('这个组合已用于窗口或编辑操作，请换一组。');
    }
    return VoiceShortcut._(code);
  }

  static VoiceShortcut? load(String? saved) {
    final fallback = standard;
    if (fallback == null || saved == null) return fallback;
    try {
      return parse(saved);
    } on FormatException {
      return fallback;
    }
  }

  Future<void> applyToHost() async {
    if (defaultTargetPlatform == TargetPlatform.macOS ||
        defaultTargetPlatform == TargetPlatform.linux) {
      await binding.invokeMethod<void>('set', code);
    }
  }
}
