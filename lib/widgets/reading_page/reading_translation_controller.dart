import 'dart:async';
import 'dart:convert';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/page/reader_handle.dart';
import 'package:anx_reader/enums/ai_prompts.dart';
import 'package:anx_reader/enums/translation_mode.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/service/translate/reading_translation.dart';
import 'package:anx_reader/service/translate/selection_translation.dart';
import 'package:anx_reader/utils/webView/epub_webview_controller.dart';
import 'package:anx_reader/widgets/reading_page/reading_translation_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pointer_interceptor/pointer_interceptor.dart';

/// Bound to one open book. No saved option or message from a WebView can
/// authorize the first request. Only the native settings dialog can do that.
class ReadingTranslationController extends ChangeNotifier {
  ReadingTranslationController(this.bookId, this.lookup);
  final int bookId;
  final Future<List<String>> Function(String term, String source) lookup;
  EpubWebViewController? _web;
  ReadingTranslationSession? _session;
  Timer? _entryTimer;
  bool _closed = false;
  bool _ready = false;
  bool _editing = false;
  bool _offer = false;
  bool _busy = false;
  bool _paused = false;
  int _id = 0;

  bool get active => _session != null;
  TranslationModeEnum get display =>
      _session?.options.display ?? TranslationModeEnum.off;

  void bind(EpubWebViewController web) {
    _web = web;
    _ready = false;
    web.addJavaScriptHandler(
      handlerName: 'translateReadingBatch',
      callback: (args) async {
        final request = args.firstOrNull;
        final session = _session;
        if (_closed ||
            web != _web ||
            session == null ||
            _paused ||
            _busy ||
            request is! Map ||
            request['id'] != _id) {
          return null;
        }
        final page = request['page'] ?? 0;
        if (page is! int || page < 0 || page > session.options.ahead) {
          return null;
        }
        _busy = true;
        notifyListeners();
        try {
          final result = await session.translate(
            (request['parts'] as List).cast<String>(),
            request['context'] as String? ?? '',
            page: page,
          );
          return session == _session && !_closed ? result : null;
        } catch (_) {
          if (session == _session && !_closed) _paused = true;
          return null;
        } finally {
          if (session == _session && !_closed) {
            _busy = false;
            notifyListeners();
          }
        }
      },
    );
    web.addJavaScriptHandler(
      handlerName: 'readingTranslationPaused',
      callback: (args) {
        if (!_closed &&
            _session != null &&
            web == _web &&
            args.firstOrNull == _id) {
          _paused = true;
          notifyListeners();
        }
      },
    );
  }

  void loaded() {
    if (_closed) return;
    _ready = true;
    if (active) {
      if (!_paused) unawaited(_sendOptions());
      return;
    }
    _offer = true;
    notifyListeners();
    _entryTimer?.cancel();
    _entryTimer = Timer(const Duration(seconds: 9), dismiss);
  }

  void dismiss() {
    _entryTimer?.cancel();
    if (!_offer || _closed) return;
    _offer = false;
    notifyListeners();
  }

  Future<void> configure(BuildContext context, WidgetRef ref) async {
    if (_closed || _editing) return;
    _editing = true;
    final bookKey = ReaderScope.of(context)?.privacyKey;
    dismiss();
    try {
      final choice = await showDialog<ReadingTranslationChoice>(
        context: context,
        builder: (_) => ReadingTranslationDialog(
          bookKey: bookKey,
          initial: _session?.options ?? ReadingTranslationOptions.load(bookId),
          active: active,
          paused: _paused,
          sources: _session?.sources ?? const [],
        ),
      );
      if (_closed || !context.mounted || choice == null) return;
      final options = choice.options;
      if (options.display == TranslationModeEnum.off) {
        stop();
        return;
      }
      final old = _session;
      final reuse =
          old != null &&
          old.options.sameTranslation(options) &&
          old.model?.provider == choice.provider &&
          old.instruction == Prefs().getAiPrompt(AiPrompts.fullTextTranslate);
      if (reuse) {
        old.options = options;
      } else {
        old?.close();
        ++_id;
        _busy = false;
        _session = ReadingTranslationSession(
          options,
          bookKey: bookKey,
          model: options.ai
              ? TranslationModelSession(
                  choice.provider!,
                  ref.read(selectionModelProvider),
                  bookKey: bookKey,
                )
              : null,
          lookup: lookup,
        );
      }
      _paused = false;
      notifyListeners();
      unawaited(options.save(bookId));
      await _sendOptions();
    } finally {
      _editing = false;
    }
  }

  Future<void> _sendOptions() async {
    if (!_ready || _closed) return;
    final id = _id;
    final options = _session?.options.bridge(id);
    try {
      await _web?.execute(
        'window.setReadingTranslation(${jsonEncode(options)});',
      );
    } catch (_) {
      if (!_closed && id == _id && active) {
        _paused = true;
        notifyListeners();
      }
    }
  }

  void stop() {
    ++_id;
    _session?.close();
    _session = null;
    _paused = false;
    _busy = false;
    notifyListeners();
    unawaited(_sendOptions());
  }

  @override
  void dispose() {
    _closed = true;
    _entryTimer?.cancel();
    _session?.close();
    _session = null;
    _web = null;
    super.dispose();
  }
}

class ReadingTranslationShortcut extends StatelessWidget {
  const ReadingTranslationShortcut({
    super.key,
    required this.controller,
    required this.onPressed,
  });
  final ReadingTranslationController controller;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final c = controller;
      if (!c._offer && !c._busy && !c._paused) return const SizedBox.shrink();
      final l = L10n.of(context);
      return SafeArea(
        child: Align(
          alignment: Alignment.topRight,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 24, 16, 0),
            child: PointerInterceptor(
              child: Material(
                elevation: 2,
                shape: const StadiumBorder(),
                color: Theme.of(context).colorScheme.surfaceContainerHigh,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: TextButton.icon(
                        key: const ValueKey('read-along-open'),
                        onPressed: onPressed,
                        icon: c._busy
                            ? const SizedBox.square(
                                dimension: 15,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : Icon(
                                c._paused
                                    ? Icons.error_outline
                                    : Icons.translate,
                                size: 18,
                              ),
                        label: Text(
                          c._paused ? l.readAlongPaused : l.readAlong,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                    IconButton(
                      key: const ValueKey('read-along-dismiss'),
                      tooltip: c.active
                          ? l.readAlongStop
                          : MaterialLocalizations.of(context)
                                .closeButtonTooltip,
                      icon: const Icon(Icons.close, size: 18),
                      onPressed: c.active ? c.stop : c.dismiss,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}
