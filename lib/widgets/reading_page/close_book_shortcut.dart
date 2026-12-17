import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';

/// Listen for the lifetime of the reader, including when its toolbar has focus.
class CloseBookShortcut extends StatefulWidget {
  const CloseBookShortcut({super.key, required this.child});

  final Widget child;

  static String? get label => switch (defaultTargetPlatform) {
    TargetPlatform.macOS => '⌘W',
    TargetPlatform.windows => 'Ctrl+W / Ctrl+F4',
    TargetPlatform.linux => 'Ctrl+W',
    _ => null,
  };

  @override
  State<CloseBookShortcut> createState() => _CloseBookShortcutState();
}

class _CloseBookShortcutState extends State<CloseBookShortcut> {
  static const _macClose = EventChannel('anx/reader/close');
  StreamSubscription<dynamic>? _nativeEvents;

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_handleKey);
    if (defaultTargetPlatform == TargetPlatform.macOS) {
      // WKWebView can own the first responder and bypass Flutter's key events.
      _nativeEvents = _macClose.receiveBroadcastStream().listen(
        (_) => _close(),
      );
    }
  }

  bool _handleKey(KeyEvent event) {
    if (event is! KeyDownEvent || event.synthesized) return false;
    final shortcut = switch (defaultTargetPlatform) {
      TargetPlatform.macOS => const SingleActivator(
        LogicalKeyboardKey.keyW,
        meta: true,
      ),
      TargetPlatform.windows when event.logicalKey == LogicalKeyboardKey.f4 =>
        const SingleActivator(LogicalKeyboardKey.f4, control: true),
      TargetPlatform.windows || TargetPlatform.linux => const SingleActivator(
        LogicalKeyboardKey.keyW,
        control: true,
      ),
      _ => null,
    };
    return shortcut != null &&
        shortcut.accepts(event, HardwareKeyboard.instance) &&
        _close();
  }

  bool _close() {
    if (!mounted ||
        ModalRoute.of(context)?.isCurrent != true ||
        !Navigator.of(context).canPop() ||
        SmartDialog.checkExist()) {
      return false;
    }
    final focus = FocusManager.instance.primaryFocus?.context;
    if (focus?.findAncestorWidgetOfExactType<EditableText>() != null) {
      return false;
    }
    // Use the same pop as the reader's back button. The existing dispose
    // handlers persist progress and reading time and schedule a sync.
    Navigator.of(context).pop();
    return true;
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_handleKey);
    unawaited(_nativeEvents?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
