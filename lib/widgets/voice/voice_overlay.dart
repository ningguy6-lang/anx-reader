import '../../service/tts/tts_handler.dart';
import '../../service/tts/base_tts.dart';

import 'dart:async';
import 'dart:math' as math;

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/service/voice/shortcut.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:pointer_interceptor/pointer_interceptor.dart';

import 'assistant_dialog.dart';

/// Keep the global button out of modal dialogs, menus and bottom sheets.
class VoiceRouteObserver extends NavigatorObserver {
  final onPage = ValueNotifier(false);

  @override
  void didChangeTop(Route<dynamic> topRoute, Route<dynamic>? previousTopRoute) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (navigator != null) onPage.value = topRoute is PageRoute;
    });
  }
}

class VoiceOverlay extends StatefulWidget {
  const VoiceOverlay({super.key, required this.observer, required this.child});
  final VoiceRouteObserver observer;
  final Widget child;

  @override
  State<VoiceOverlay> createState() => _VoiceOverlayState();
}

class _VoiceOverlayState extends State<VoiceOverlay> {
  Offset? _position;
  bool _open = false;
  StreamSubscription<dynamic>? _menu;

  @override
  void initState() {
    super.initState();
    unawaited(_setupShortcut());
    if (defaultTargetPlatform == TargetPlatform.macOS) {
      // AppKit can receive the shortcut while the book's WKWebView has focus.
      _menu = const EventChannel('anx/voice/shortcut')
          .receiveBroadcastStream()
          .listen((_) => _launch());
    }
  }

  Future<void> _setupShortcut() async {
    try {
      await Prefs().voiceShortcut?.applyToHost();
    } on MissingPluginException {
      // Hosts without a native menu can still handle Flutter key events.
    } on PlatformException {
      // Flutter shortcuts remain available if the native menu is unavailable.
    }
  }

  @override
  void dispose() {
    unawaited(_menu?.cancel());
    super.dispose();
  }

  Future<void> _launch() async {
    final context = widget.observer.navigator?.overlay?.context;
    if (context == null ||
        _open ||
        !widget.observer.onPage.value ||
        SmartDialog.checkExist()) {
      return;
    }
    setState(() => _open = true);
    try {
      await openVoiceAssistant(context);
    } finally {
      if (mounted) setState(() => _open = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Prefs(),
      builder: (_, child) {
        final shortcut = Prefs().voiceShortcut;
        return CallbackShortcuts(
          bindings: {
            if (shortcut != null)
              shortcut.activator: _launch
            else ...{
              VoiceShortcut.macDefault.activator: _launch,
              VoiceShortcut.pcDefault.activator: _launch,
            },
          },
          child: Stack(
            fit: StackFit.expand,
            children: [
              child!,
              if (!_open &&
                  Prefs().showVoiceAssistant &&
                  MediaQuery.viewInsetsOf(context).bottom == 0)
                ValueListenableBuilder(
                  valueListenable: widget.observer.onPage,
                  builder: (_, visible, _) => visible
                      ? SafeArea(
                          child: ValueListenableBuilder<TtsStateEnum>(
                            valueListenable: TtsHandler().ttsStateNotifier,
                            builder: (_, state, child) => Padding(
                              padding: EdgeInsets.only(
                                bottom: state == TtsStateEnum.stopped ? 0 : 108,
                              ),
                              child: LayoutBuilder(builder: _buildButton),
                            ),
                          ),
                        )
                      : const SizedBox.shrink(),
                ),
            ],
          ),
        );
      },
      child: widget.child,
    );
  }

  Widget _buildButton(BuildContext context, BoxConstraints bounds) {
    const size = 48.0;
    final lastX = math.max(0.0, bounds.maxWidth - size);
    final lastY = math.max(0.0, bounds.maxHeight - size);
    Offset constrain(Offset p) =>
        Offset(p.dx.clamp(0.0, lastX), p.dy.clamp(0.0, lastY));
    final position = constrain(_position ?? Offset(lastX - 16, lastY * .65));
    return Stack(
      children: [
        Positioned(
          top: position.dy,
          left: position.dx,
          child: PointerInterceptor(
            child: GestureDetector(
              onPanUpdate: (event) => setState(() {
                _position = constrain(
                  constrain(_position ?? position) + event.delta,
                );
              }),
              child: Semantics(
                label: '语音助手',
                child: Material(
                  elevation: 3,
                  shape: const CircleBorder(),
                  color: Theme.of(context).colorScheme.primaryContainer,
                  child: SizedBox.square(
                    dimension: size,
                    child: IconButton(
                      icon: const Icon(Icons.mic_rounded),
                      color: Theme.of(context).colorScheme.onPrimaryContainer,
                      onPressed: _launch,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
