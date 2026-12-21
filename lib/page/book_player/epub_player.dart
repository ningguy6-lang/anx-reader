import 'package:anx_reader/models/reading_info.dart';
import 'package:flutter/services.dart' show HardwareKeyboard;

import 'dart:async';

import 'package:anx_reader/service/reading/reading_session.dart';

import 'dart:convert';
import 'dart:io' show File;
import 'dart:ui';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/dao/book.dart';
import 'package:anx_reader/service/vault/session.dart';
import 'package:anx_reader/dao/book_note.dart';
import 'package:anx_reader/enums/page_turn_mode.dart';
import 'package:anx_reader/enums/reading_info.dart';
import 'package:anx_reader/enums/writing_mode.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/main.dart';
import 'package:anx_reader/models/book.dart';
import 'package:anx_reader/models/book_style.dart';
import 'package:anx_reader/models/bookmark.dart';
import 'package:anx_reader/models/font_model.dart';
import 'package:anx_reader/models/read_theme.dart';
import 'package:anx_reader/models/reading_rules.dart';
import 'package:anx_reader/service/book_player/book_search.dart';
import 'package:anx_reader/models/toc_item.dart';
import 'package:anx_reader/page/book_player/image_viewer.dart';
import 'package:anx_reader/page/home_page.dart';
import 'package:anx_reader/page/reader_handle.dart';
import 'package:anx_reader/providers/book_list.dart';
import 'package:anx_reader/providers/book_toc.dart';
import 'package:anx_reader/service/ai/privacy.dart';
import 'package:anx_reader/providers/bookmark.dart';
import 'package:anx_reader/providers/chapter_content_bridge.dart';
import 'package:anx_reader/providers/current_reading.dart';
import 'package:anx_reader/service/book_player/book_player_server.dart';
import 'package:anx_reader/providers/toc_search.dart';
import 'package:anx_reader/service/tts/base_tts.dart';
import 'package:anx_reader/service/tts/models/tts_sentence.dart';
import 'package:anx_reader/service/tts/tts_handler.dart';
import 'package:anx_reader/service/tts/tts_text_buffer.dart';
import 'package:anx_reader/utils/coordinates_to_part.dart';
import 'package:anx_reader/utils/js/convert_dart_color_to_js.dart';
import 'package:anx_reader/utils/platform_utils.dart';
import 'package:anx_reader/models/book_note.dart';
import 'package:anx_reader/utils/log/common.dart';
import 'package:anx_reader/utils/webView/epub_webview.dart';
import 'package:anx_reader/utils/webView/epub_webview_controller.dart';
import 'package:anx_reader/utils/webView/generate_url.dart';
import 'package:anx_reader/utils/webView/webview_console_message.dart';
import 'package:anx_reader/widgets/bookshelf/book_cover.dart';
import 'package:anx_reader/widgets/context_menu/context_menu.dart';
import 'package:anx_reader/widgets/reading_page/more_settings/page_turning/diagram.dart';
import 'package:anx_reader/widgets/reading_page/more_settings/page_turning/types_and_icons.dart';
import 'package:anx_reader/widgets/reading_page/reading_translation_controller.dart';
import 'package:anx_reader/widgets/reading_page/style_widget.dart';
import 'package:battery_plus/battery_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:iconsx_plus/iconsx_plus.dart';
import 'package:pointer_interceptor/pointer_interceptor.dart';
import 'package:url_launcher/url_launcher.dart';

import 'minute_clock.dart';

class EpubPlayer extends ConsumerStatefulWidget {
  final Book book;
  final ReaderProgress progress;
  final String? cfi;
  final Function showOrHideAppBarAndBottomBar;
  final Function onLoadEnd;
  final List<ReadTheme> initialThemes;
  final Function updateParent;

  const EpubPlayer({
    super.key,
    required this.showOrHideAppBarAndBottomBar,
    required this.book,
    required this.progress,
    this.cfi,
    required this.onLoadEnd,
    required this.initialThemes,
    required this.updateParent,
  });

  @override
  ConsumerState<EpubPlayer> createState() => EpubPlayerState();
}

class EpubPlayerState extends ConsumerState<EpubPlayer>
    with TickerProviderStateMixin {
  late EpubWebViewController webViewController;
  late ContextMenu contextMenu;
  late final ReadingSession source;
  String cfi = '';
  double percentage = 0.0;
  String chapterTitle = '';
  String chapterHref = '';
  int chapterCurrentPage = 0;
  int chapterTotalPages = 0;
  OverlayEntry? contextMenuEntry;
  String? selectedExcerpt;
  AnimationController? _animationController;
  Animation<double>? _animation;
  bool showHistory = false;
  bool canGoBack = false;
  bool canGoForward = false;
  late Book book;
  late final String _readerFile;
  String? backgroundColor;
  String? textColor;
  Timer? styleTimer;
  String bookmarkCfi = '';
  bool bookmarkExists = false;
  WritingModeEnum writingMode = WritingModeEnum.horizontalTb;
  String? _lastSelectionContextText;
  bool _selectionClearLocked = false;
  bool _selectionClearPending = false;

  // Scroll wheel debounce
  Timer? _scrollDebounceTimer;
  double _accumulatedScrollDelta = 0;
  static const double _scrollThreshold = 50.0;

  // to know anytime if we are on top of navigation stack
  bool get _isTopOfNavigationStack =>
      ModalRoute.of(context)?.isCurrent ?? false;

  void prevPage() {
    webViewController.execute('''
      if (typeof clearSelection === 'function') { clearSelection(); }
      prevPage();
      ''');
  }

  void nextPage() {
    webViewController.execute('''
      if (typeof clearSelection === 'function') { clearSelection(); }
      nextPage();
      ''');
  }

  void prevChapter() {
    webViewController.execute('''
      prevSection()
      ''');
  }

  void nextChapter() {
    webViewController.execute('''
      nextSection()
      ''');
  }

  late final readingTranslation = ReadingTranslationController(
    widget.book.id,
    translationExamples,
  );

  Future<void> openReadingTranslation() async {
    widget.showOrHideAppBarAndBottomBar(false);
    ReaderScope.of(context)?.page?.releaseReaderFocusForChrome();
    await readingTranslation.configure(context, ref);
    if (mounted) restoreReaderFocus();
  }

  Future<void> goToPercentage(double value) async {
    await webViewController.execute('''
      goToPercent($value); 
      ''');
  }

  void setSelectionClearLocked(bool locked, {bool keepOverlay = false}) {
    _selectionClearLocked = locked;
    if (!locked && _selectionClearPending) {
      _selectionClearPending = false;
      // A modal above the translation panel can blur the WebView. Keep the
      // captured selection available for translation after closing the modal.
      if (keepOverlay) return;
      _lastSelectionContextText = null;
      removeOverlay();
      restoreReaderFocus();
    }
  }

  void restoreReaderFocus() {
    // CEF may still hold GTK/browser focus after a page click dismissed the
    // menu; release it so arrow keys reach Flutter again.
    webViewController.setBrowserFocus(false);
    webViewController.execute(
      "try { window.__anxResetClickSuppress && window.__anxResetClickSuppress(); } catch (_) {}",
    );
    ReaderScope.of(context)?.page?.requestReaderFocus();
  }

  void changeTheme(ReadTheme readTheme) {
    textColor = readTheme.textColor;
    backgroundColor = readTheme.backgroundColor;

    String bc = convertDartColorToJs(readTheme.backgroundColor);
    String tc = convertDartColorToJs(readTheme.textColor);

    webViewController.execute('''
      changeStyle({
        backgroundColor: '#$bc',
        fontColor: '#$tc',
      })
      ''');
  }

  void changeStyle(BookStyle? bookStyle) {
    styleTimer?.cancel();
    String bgimgUrl = Prefs().bgimg.getEffectiveUrl(
      isDarkMode: isDarkMode,
      autoAdjust: Prefs().autoAdjustReadingTheme,
    );

    styleTimer = Timer(const Duration(milliseconds: 300), () {
      if (!mounted) return;
      BookStyle style = bookStyle ?? Prefs().bookStyle;
      webViewController.execute('''
      changeStyle({
        fontSize: ${style.fontSize},
        spacing: ${style.lineHeight},
        fontWeight: ${style.fontWeight},
        paragraphSpacing: ${style.paragraphSpacing},
        topMargin: ${Prefs().readingInfo.header.reserve(style.topMargin)},
        bottomMargin: ${Prefs().readingInfo.footer.reserve(style.bottomMargin)},
        sideMargin: ${style.sideMargin},
        letterSpacing: ${style.letterSpacing},
        textIndent: ${style.indent},
        maxColumnCount: ${style.maxColumnCount},
        columnThreshold: ${style.columnThreshold},
        writingMode: '${Prefs().writingMode.code}',
        textAlign: '${Prefs().textAlignment.code}',
        backgroundImage: '$bgimgUrl',
        bgimgBlur: ${Prefs().bgimg.blur},
        bgimgOpacity: ${Prefs().bgimg.opacity},
        bgimgFit: '${Prefs().bgimgFit.code}',
        customCSS: `${Prefs().customCSS.replaceAll('`', '\\`')}`,
        customCSSEnabled: ${Prefs().customCSSEnabled},
        useBookStyles: ${Prefs().useBookStyles},
        headingFontSize: ${style.headingFontSize},
        codeHighlightTheme: '${Prefs().codeHighlightTheme.code}',
      })
      ''');
    });
  }

  void changeBgimgEffect() {
    if (!mounted) return;
    final bgimg = Prefs().bgimg;
    final bgimgUrl = bgimg.getEffectiveUrl(
      isDarkMode: isDarkMode,
      autoAdjust: Prefs().autoAdjustReadingTheme,
    );
    webViewController.execute('''
      changeStyle({
        backgroundImage: '$bgimgUrl',
        bgimgBlur: ${bgimg.blur},
        bgimgOpacity: ${bgimg.opacity},
        bgimgFit: '${Prefs().bgimgFit.code}',
      })
    ''');
  }

  void changeReadingRules(ReadingRules readingRules) {
    webViewController.execute('''
      readingFeatures({
        convertChineseMode: '${readingRules.convertChineseMode.name}',
      })
    ''');
  }

  late FontModel _displayedFont;
  bool _fontReady = false;

  void _refreshReadingFont() {
    if (!mounted || !_fontReady) return;
    final font = Prefs().readingFontFor(book.id);
    if (_displayedFont == font) return;
    _displayedFont = font;
    webViewController.execute('changeStyle(${jsonEncode(font.readerStyle)})');
  }

  void changePageTurnStyle(PageTurn pageTurnStyle) {
    _scrollDebounceTimer?.cancel();
    _accumulatedScrollDelta = 0;
    webViewController.execute('''
      changeStyle({
        pageTurnStyle: '${pageTurnStyle.name}',
      })
    ''');
  }

  void goToHref(String href) =>
      webViewController.execute("void goToHref(${jsonEncode(href)})");

  void goToCfi(String cfi) =>
      webViewController.execute("void goToCfi(${jsonEncode(cfi)})");

  void addAnnotation(BookNote bookNote) {
    webViewController.execute(
      'addAnnotation(${jsonEncode(bookNote.toJson())})',
    );
  }

  void addBookmark(BookmarkModel bookmark) {
    webViewController.execute('''
      addAnnotation({
        id: ${bookmark.id},
        type: 'bookmark',
        value: '${bookmark.cfi}',
        color: '#000000',
        note: 'None',
      })
      ''');
  }

  void addBookmarkHere() {
    webViewController.execute('''
      addBookmarkHere()
      ''');
  }

  void removeAnnotation(String cfi) =>
      webViewController.execute("removeAnnotation(${jsonEncode(cfi)})");

  void clearSearch() {
    ref.read(tocSearchProvider.notifier).clear();
    _clearSearchHighlights();
  }

  Future<void> search(String text) async {
    final keyword = text.trim();
    if (keyword.isEmpty) {
      clearSearch();
      return;
    }
    final notifier = ref.read(tocSearchProvider.notifier);
    final generation = notifier.start(keyword);
    bool current() => mounted && notifier.isCurrent(generation);
    try {
      final report = await searchBookText(
        webViewController,
        keyword,
        visible: true,
        isCurrent: current,
        onBatch: (batch, progress) {
          if (current()) notifier.append(batch, progress);
        },
      );
      if (current()) notifier.finish(report.warning);
    } catch (_) {
      if (current()) notifier.finish('搜索未完成，请重试。');
    }
  }

  void _clearSearchHighlights() {
    webViewController.execute("clearSearch()");
  }

  String? _ttsCfi;
  List<String?> get ttsRolePositions => _ttsBuffer.rolePositions(_ttsCfi);

  late final _ttsBuffer = TtsTextBuffer(
    autoNext: () => Prefs().ttsAutoNextChapter,
    background: () =>
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed,
    load: (cross) async {
      final result = await webViewController.callAsyncJavaScript(
        functionBody: 'return await ttsReadAhead($cross)',
      );
      final batch = result.value;
      if (batch is! Map) return null;
      return (
        sentences: _parseTtsSentences(batch['sentences']),
        complete: batch['complete'] == true,
      );
    },
    restore: (cfi) async {
      final result = await webViewController.callAsyncJavaScript(
        functionBody: 'return await ttsRestorePosition(${jsonEncode(cfi)})',
      );
      if (result.value == true) _ttsCfi = cfi;
      return result.value == true;
    },
  );

  Future<String> _readTts(String expression) async {
    // Read the range in the same JS turn as the cursor move. A later query
    // could attach a correction to the next occurrence of identical text.
    final result = await webViewController.callAsyncJavaScript(
      functionBody: '''
        const text = (await $expression) || "";
        if (!text) return {text};
        try {
          const detail = window.ttsCurrentDetail();
          if (detail?.text === text) return {text, cfi: detail.cfi};
        } catch (_) {}
        return {text};
      ''',
    );
    final sentence = _parseTtsSentence(result.value);
    _ttsCfi = sentence?.cfi;
    return sentence?.text ?? '';
  }

  Future<String> initTts({String? fromCfi}) {
    final start = fromCfi != null && fromCfi.isNotEmpty
        ? 'window.ttsFromCfi(${jsonEncode(fromCfi)})'
        : 'window.ttsHere()';
    return _ttsBuffer.move(() => _readTts(start));
  }

  void ttsSyncPosition() => unawaited(_ttsBuffer.synchronize());

  void ttsStop() => unawaited(
    _ttsBuffer.stop(() async {
      if (mounted) await webViewController.execute('ttsStop()');
    }),
  );

  Future<String> ttsNext() =>
      _ttsBuffer.next(() => _readTts('ttsNext(${Prefs().ttsAutoNextChapter})'));

  Future<String> ttsPrev() => _ttsBuffer.move(() => _readTts('ttsPrev()'));

  Future<String> ttsPrevSection() =>
      _ttsBuffer.move(() => _readTts('ttsPrevSection()'));

  Future<String> ttsNextSection() =>
      _ttsBuffer.move(() => _readTts('ttsNextSection()'));

  Future<String> ttsPrepare() async =>
      _ttsBuffer.preview ?? _jsString(await webViewController.callAsyncJavaScript(
        functionBody: 'return ttsPrepare() || ""',
      ));

  Future<List<String>> ttsRolePreview() => _ttsBuffer.rolePreview();

  TtsSentence? _parseTtsSentence(dynamic value) {
    if (value is Map<dynamic, dynamic>) {
      try {
        return TtsSentence.fromMap(value);
      } catch (_) {
        return null;
      }
    }
    return null;
  }

  List<TtsSentence> _parseTtsSentences(dynamic value) {
    if (value is! List) return const [];

    final sentences = <TtsSentence>[];
    for (final item in value) {
      final sentence = _parseTtsSentence(item);
      if (sentence != null) {
        sentences.add(sentence);
      }
    }
    return sentences;
  }

  Future<TtsSentence?> ttsCurrentDetail() async {
    final result = await webViewController.callAsyncJavaScript(
      functionBody: 'return ttsCurrentDetail()',
    );
    return _parseTtsSentence(result.value);
  }

  Future<List<TtsSentence>> ttsCollectDetails({
    required int count,
    bool includeCurrent = false,
    int offset = 1,
  }) async {
    final result = await webViewController.callAsyncJavaScript(
      functionBody:
          'return ttsCollectDetails($count, ${includeCurrent ? 'true' : 'false'}, $offset)',
    );
    return _parseTtsSentences(result.value);
  }

  String _jsString(EpubJavaScriptResult result) =>
      result.value?.toString() ?? '';

  Future<void> ttsHighlightByCfi(String cfi) async {
    await webViewController.callAsyncJavaScript(
      functionBody: 'return ttsHighlightByCfi(${jsonEncode(cfi)})',
    );
  }

  Future<bool> _webHandlesWheel() async =>
      (await webViewController.evaluate(
        'window.isFootNoteOpen?.() || (window.reader?.view?.renderer?.zoom ?? 1) > 1',
      )) ==
      true;

  void backHistory() {
    webViewController.execute("back()");
  }

  void forwardHistory() {
    webViewController.execute("forward()");
  }

  void refreshToc() {
    webViewController.execute("refreshToc()");
  }

  Future<String> theChapterContent() async =>
      (await webViewController.evaluate("theChapterContent()")).toString();

  Future<String> previousContent(int count) async =>
      (await webViewController.evaluate("previousContent($count)")).toString();

  Future<List<String>> translationExamples(
    String term,
    String selection,
  ) async {
    if (!mounted || term.isEmpty || !selection.contains(term)) return const [];
    final result = await webViewController.callAsyncJavaScript(
      functionBody:
          'return await window.findTranslationExamples('
          '${jsonEncode(term)}, ${jsonEncode(selection)})',
    );
    final value = result.value;
    return value is List
        ? value.whereType<String>().take(3).toList()
        : const [];
  }

  Future<String> _getCurrentChapterContent({int? maxCharacters}) async {
    return (await source.read(limit: maxCharacters ?? 100000)).text;
  }

  Future<String> _getChapterContentByHref(
    String href, {
    int? maxCharacters,
  }) async {
    if (href.isEmpty) return '';
    return (await source.read(href: href, limit: maxCharacters ?? 100000)).text;
  }

  Future<bool> returnToSource(SourceRange quote) async {
    if (!await source.matches(quote) || !mounted) return false;
    final value = await webViewController.callAsyncJavaScript(
      functionBody:
          'return !!(await window.reader.view.goTo(${jsonEncode(quote.focusCfi ?? quote.cfi)}))',
    );
    return value.value == true;
  }

  void resumeReader() {
    if (!mounted) return;
    _registerChapterContentBridge();
    refreshToc();
  }

  void _registerChapterContentBridge() {
    if (ReaderScope.of(context)?.active != true) return;
    ref
        .read(chapterContentBridgeProvider.notifier)
        .attach(
          ChapterContentHandlers(
            bookKey: widget.book.privacyKey,
            source: source,
            fetchCurrentChapter: ({int? maxCharacters}) =>
                _getCurrentChapterContent(maxCharacters: maxCharacters),
            fetchChapterByHref: (href, {int? maxCharacters}) =>
                _getChapterContentByHref(href, maxCharacters: maxCharacters),
          ),
        );
  }

  Future<void> _handleExternalLink(dynamic rawLink) async {
    String? normalizeExternalLink(dynamic raw) {
      if (raw == null) {
        return null;
      }
      if (raw is String && raw.trim().isNotEmpty) {
        return raw.trim();
      }
      if (raw is Map && raw['href'] is String) {
        final href = raw['href'].toString().trim();
        return href.isEmpty ? null : href;
      }
      return null;
    }

    final link = normalizeExternalLink(rawLink);
    if (!mounted || link == null) {
      return;
    }

    final uri = Uri.tryParse(link);
    if (uri == null || uri.scheme.isEmpty || uri.scheme == 'javascript') {
      AnxLog.warning('Ignored invalid external link');
      return;
    }

    final shouldOpen = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        final l10n = L10n.of(dialogContext);
        return AlertDialog(
          title: Text(l10n.readingPageOpenExternalLinkTitle),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(l10n.readingPageOpenExternalLinkMessage),
              const SizedBox(height: 8),
              SelectableText(link),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: Text(l10n.commonCancel),
            ),
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: Text(l10n.readingPageOpenExternalLinkAction),
            ),
          ],
        );
      },
    );

    if (shouldOpen != true) {
      return;
    }

    final opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!opened) {
      AnxLog.warning('Failed to open external link');
    }
  }

  void onClick(Map<String, dynamic> location) {
    ReaderScope.of(context)?.page?.resetAwakeTimer();
    if (contextMenuEntry != null) {
      removeOverlay();
      return;
    }
    final x = location['x'];
    final y = location['y'];

    PageTurningType action;
    final pageTurnMode = PageTurnMode.fromCode(Prefs().pageTurnMode);
    final mirror =
        pageTurnMode == PageTurnMode.simple &&
        Prefs().pageTurnStyle.isRightToLeft;
    final part = coordinatesToPart(mirror ? 1.0 - x : x, y);

    if (pageTurnMode == PageTurnMode.simple) {
      // Use predefined page turning types
      final currentPageTurningType = Prefs().pageTurningType;
      final pageTurningType = pageTurningTypes[currentPageTurningType];
      action = pageTurningType[part];

      // Apply swap if enabled
      if (Prefs().swapPageTurnArea) {
        if (action == PageTurningType.prev) {
          action = PageTurningType.next;
        } else if (action == PageTurningType.next) {
          action = PageTurningType.prev;
        }
      }
    } else {
      // Use custom configuration
      final customConfig = Prefs().customPageTurnConfig;
      action = PageTurningType.values[customConfig[part]];
    }

    if (!Prefs().tapTurnsPage) {
      if (action == PageTurningType.prev || action == PageTurningType.next) {
        return;
      }
    }

    switch (action) {
      case PageTurningType.prev:
        prevPage();
        break;
      case PageTurningType.next:
        nextPage();
        break;
      case PageTurningType.menu:
        widget.showOrHideAppBarAndBottomBar(true);
        break;
      case PageTurningType.none:
        break;
    }
  }

  Future<void> renderAnnotations(EpubWebViewController controller) async {
    List<BookNote> annotationList = await bookNoteDao.selectBookNotesByBookId(
      widget.book.id,
    );
    String allAnnotations = jsonEncode(
      annotationList.map((e) => e.toJson()).toList(),
    ).replaceAll('\'', '\\\'');
    controller.execute('''
     const allAnnotations = $allAnnotations
     renderAnnotations()
    ''');
  }

  void getThemeColor() {
    final prefs = Prefs();
    final saved = prefs.readTheme;
    final theme = prefs.resolveTheme(widget.initialThemes);
    if (!prefs.autoAdjustReadingTheme && saved.toJson() != theme.toJson()) {
      unawaited(prefs.saveReadThemeToPrefs(theme));
    }
    backgroundColor = theme.backgroundColor;
    textColor = theme.textColor;
  }

  Future<void> setHandler(EpubWebViewController controller) async {
    controller.addJavaScriptHandler(
      handlerName: 'onLoadEnd',
      callback: (args) {
        if (!mounted || controller != webViewController) return;
        _fontReady = true;
        _refreshReadingFont();
        readingTranslation.loaded();
        widget.onLoadEnd();
      },
    );

    controller.addJavaScriptHandler(
      handlerName: 'onRelocated',
      callback: (args) {
        Map<String, dynamic> location = args[0];
        if (cfi == location['cfi']) return;
        // if (chapterHref != location['chapterHref']) {
        //   refreshToc();
        // }
        setState(() {
          cfi = location['cfi'] ?? '';
          percentage =
              double.tryParse(location['percentage'].toString()) ?? 0.0;
          chapterTitle = location['chapterTitle'] ?? '';
          chapterHref = location['chapterHref'] ?? '';
          chapterCurrentPage = location['chapterCurrentPage'] ?? 0;
          chapterTotalPages = location['chapterTotalPages'] ?? 0;
          bookmarkExists = location['bookmark']['exists'] ?? false;
          bookmarkCfi = location['bookmark']['cfi'] ?? '';
          writingMode = WritingModeEnum.fromCode(location['writingMode'] ?? '');
        });
        if (ReaderScope.of(context)?.active != true) return;
        ref
            .read(currentReadingProvider.notifier)
            .update(
              cfi: cfi,
              percentage: percentage,
              chapterTitle: chapterTitle,
              chapterHref: chapterHref,
              chapterCurrentPage: chapterCurrentPage,
              chapterTotalPages: chapterTotalPages,
            );
        widget.updateParent();
        saveReadingProgress();
        ReaderScope.of(context)?.page?.resetAwakeTimer();
      },
    );
    controller.addJavaScriptHandler(
      handlerName: 'onClick',
      callback: (args) {
        Map<String, dynamic> location = args[0];
        onClick(location);
      },
    );
    controller.addJavaScriptHandler(
      handlerName: 'onExternalLink',
      callback: (args) async {
        final payload = args.isNotEmpty ? args.first : null;
        await _handleExternalLink(payload);
      },
    );
    controller.addJavaScriptHandler(
      handlerName: 'onSetToc',
      callback: (args) {
        List<dynamic> t = args[0];
        final toc = t.map((i) => TocItem.fromJson(i)).toList();
        if (ReaderScope.of(context)?.active == true) {
          ref.read(bookTocProvider.notifier).setToc(toc, sourceKey: widget.book.privacyKey);
        }
      },
    );
    controller.addJavaScriptHandler(
      handlerName: 'onSelectionEnd',
      callback: (args) {
        removeOverlay();
        Map<String, dynamic> location = args[0];
        String cfi = location['cfi'];
        String text = location['text'];
        bool footnote = location['footnote'];
        final rawContextText = location['contextText']?.toString();
        _lastSelectionContextText = (rawContextText?.trim().isEmpty ?? true)
            ? null
            : rawContextText;
        double left = (location['pos']['left'] as num).toDouble();
        double top = (location['pos']['top'] as num).toDouble();
        double right = (location['pos']['right'] as num).toDouble();
        double bottom = (location['pos']['bottom'] as num).toDouble();
        showContextMenu(
          context,
          left,
          top,
          right,
          bottom,
          text,
          cfi,
          null,
          footnote,
          writingMode.isVertical ? Axis.vertical : Axis.horizontal,
          pdf: location['pdf'] == true,
          canAnnotate: location['canAnnotate'] != false,
          contextText: _lastSelectionContextText,
        );
      },
    );
    controller.addJavaScriptHandler(
      handlerName: 'onSelectionCleared',
      callback: (args) {
        if (_selectionClearLocked) {
          _selectionClearPending = true;
          return;
        }
        _lastSelectionContextText = null;
        removeOverlay();
        restoreReaderFocus();
      },
    );
    controller.addJavaScriptHandler(
      handlerName: 'onAnnotationClick',
      callback: (args) {
        Map<String, dynamic> annotation = args[0];

        if (annotation['annotation'] == null) {
          // Check if TTS is active and the click is on the currently read text
          final currentTtsState = TtsHandler().ttsStateNotifier.value;
          if (currentTtsState == TtsStateEnum.playing ||
              currentTtsState == TtsStateEnum.paused) {
            if (currentTtsState == TtsStateEnum.playing) {
              audioHandler.pause();
            } else {
              audioHandler.play();
            }
            return;
          }
        }

        int id = annotation['annotation']['id'];
        String cfi = annotation['annotation']['value'];
        String note = annotation['annotation']['note'];
        final rawContextText = annotation['contextText']?.toString();
        _lastSelectionContextText = (rawContextText?.trim().isEmpty ?? true)
            ? null
            : rawContextText;
        double left = (annotation['pos']['left'] as num).toDouble();
        double top = (annotation['pos']['top'] as num).toDouble();
        double right = (annotation['pos']['right'] as num).toDouble();
        double bottom = (annotation['pos']['bottom'] as num).toDouble();
        showContextMenu(
          context,
          left,
          top,
          right,
          bottom,
          note,
          cfi,
          id,
          false,
          writingMode.isVertical ? Axis.vertical : Axis.horizontal,
          contextText: _lastSelectionContextText,
        );
      },
    );
    controller.addJavaScriptHandler(
      handlerName: 'renderAnnotations',
      callback: (args) {
        renderAnnotations(controller);
      },
    );
    controller.addJavaScriptHandler(
      handlerName: 'onPushState',
      callback: (args) {
        Map<String, dynamic> state = args[0];
        if (!mounted) return;
        setState(() {
          canGoBack = state['canGoBack'];
          canGoForward = state['canGoForward'];
          showHistory = canGoBack || canGoForward;
        });
      },
    );
    controller.addJavaScriptHandler(
      handlerName: 'onImageClick',
      callback: (args) {
        String image = args[0];
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (context) =>
                ImageViewer(image: image, bookName: widget.book.title),
          ),
        );
      },
    );
    controller.addJavaScriptHandler(
      handlerName: 'onFootnoteClose',
      callback: (args) {
        removeOverlay();
      },
    );
    controller.addJavaScriptHandler(
      handlerName: 'onPullUp',
      callback: (args) {
        widget.showOrHideAppBarAndBottomBar(true);
      },
    );
    controller.addJavaScriptHandler(
      handlerName: 'handleBookmark',
      callback: (args) async {
        Map<String, dynamic> detail = args[0]['detail'];
        bool remove = args[0]['remove'];
        String cfi = detail['cfi'] ?? '';
        double percentage = double.parse(detail['percentage'].toString());
        String content = detail['content'];

        if (remove) {
          ref
              .read(bookmarkProvider(widget.book.id).notifier)
              .removeBookmark(cfi: cfi);
          bookmarkCfi = '';
          bookmarkExists = false;
        } else {
          BookmarkModel bookmark = await ref
              .read(bookmarkProvider(widget.book.id).notifier)
              .addBookmark(
                BookmarkModel(
                  bookId: widget.book.id,
                  cfi: cfi,
                  percentage: percentage,
                  content: content,
                  chapter: chapterTitle,
                  updateTime: DateTime.now(),
                  createTime: DateTime.now(),
                ),
              );
          bookmarkCfi = cfi;
          bookmarkExists = true;
          addBookmark(bookmark);
        }
        widget.updateParent();
        setState(() {});
      },
    );
    readingTranslation.bind(controller);
  }

  Future<void> onWebViewCreated(EpubWebViewController controller) async {
    _fontReady = false;
    if (AnxPlatform.isAndroid) {
      await InAppWebViewController.setWebContentsDebuggingEnabled(true);
    }
    if (!mounted) return;
    webViewController = controller;
    setHandler(controller);
    _registerChapterContentBridge();
  }

  int selectionGeneration = 0;

  void removeOverlay() {
    selectionGeneration++;
    selectedExcerpt = null;
    _selectionClearLocked = false;
    _selectionClearPending = false;
    if (contextMenuEntry == null || contextMenuEntry?.mounted == false) return;
    contextMenuEntry?.remove();
    contextMenuEntry = null;
  }

  Future<void> _handlePointerEvents(PointerEvent event) async {
    if (event is! PointerScrollEvent ||
        !mounted ||
        !_isTopOfNavigationStack ||
        Prefs().pageTurnStyle.isScrolling ||
        !Prefs().wheelTurnsPage) {
      return;
    }
    if (HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed) {
      _scrollDebounceTimer?.cancel();
      _accumulatedScrollDelta = 0;
      return;
    }
    if (await _webHandlesWheel() || !mounted || !_isTopOfNavigationStack) {
      return;
    }
    _accumulatedScrollDelta += event.scrollDelta.dy;

    _scrollDebounceTimer?.cancel();
    _scrollDebounceTimer = Timer(const Duration(milliseconds: 80), () {
      if (mounted &&
          _isTopOfNavigationStack &&
          Prefs().wheelTurnsPage &&
          _accumulatedScrollDelta.abs() >= _scrollThreshold) {
        if (_accumulatedScrollDelta > 0) {
          nextPage();
        } else {
          prevPage();
        }
      }
      _accumulatedScrollDelta = 0;
    });
  }

  @override
  void initState() {
    book = widget.book;
    _displayedFont = Prefs().readingFontFor(book.id);
    Prefs().readingFontRevision.addListener(_refreshReadingFont);
    final initialPath = book.fileFullPath;
    _readerFile = Server().readers.add(File(initialPath));
    source = ReadingSession.web(
      File(initialPath),
      () => webViewController,
      () => mounted && widget.book.fileFullPath == initialPath,
    );
    getThemeColor();

    contextMenu = ContextMenu(
      settings: ContextMenuSettings(hideDefaultSystemContextMenuItems: true),
      onCreateContextMenu: (hitTestResult) async {
        // webViewController.execute("showContextMenu()");
      },
      onHideContextMenu: () {
        // removeOverlay();
      },
    );
    if (Prefs().animateBooks) {
      _animationController = AnimationController(
        duration: const Duration(milliseconds: 600),
        vsync: this,
      );
      _animation = Tween<double>(
        begin: 1.0,
        end: 0.0,
      ).animate(_animationController!);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _animationController!.forward();
      });
    }
    super.initState();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
  }

  Future<void> saveReadingProgress() async {
    if (cfi == '' || widget.cfi != null) return;
    final position = cfi;
    final fraction = percentage;
    try {
      if (!await widget.progress.save(position, fraction)) return;
      book.lastReadPosition = position;
      book.readingPercentage = fraction;
      VaultSession.device.schedule();
      if (mounted) ref.read(bookListProvider.notifier).refresh();
    } catch (_) {
      AnxLog.warning('Could not save the current reading position');
    }
  }

  @override
  void dispose() {
    Server().readers.remove(_readerFile);
    Prefs().readingFontRevision.removeListener(_refreshReadingFont);
    styleTimer?.cancel();
    readingTranslation.dispose();
    _scrollDebounceTimer?.cancel();
    _animationController?.dispose();
    saveReadingProgress();
    removeOverlay();
    super.dispose();
  }

  InAppWebViewSettings initialSettings = InAppWebViewSettings(
    supportZoom: false,
    transparentBackground: true,
    isInspectable: kDebugMode,
    useHybridComposition: true,
  );

  bool get isDarkMode =>
      Theme.of(navigatorKey.currentContext!).brightness == Brightness.dark;

  void changeReadingInfo() {
    changeStyle(null);
    setState(() {});
  }

  Widget _buildHistoryCapsule() {
    final l10n = L10n.of(context);
    final buttonColor = Color(int.parse('0x$textColor')).withAlpha(200);

    // Common button style for all history navigation buttons
    final buttonStyle = TextButton.styleFrom(
      minimumSize: const Size(48, 48),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 0),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(32)),
    );

    // Helper method to create history navigation buttons
    Widget createHistoryButton(
      IconData icon,
      String label,
      VoidCallback onPressed,
    ) {
      return TextButton.icon(
        icon: Icon(icon, size: 18, color: buttonColor),
        label: Text(label, style: TextStyle(color: buttonColor, fontSize: 14)),
        onPressed: onPressed,
        style: buttonStyle,
      );
    }

    // Build buttons list
    final List<Widget> buttons = [];

    if (canGoBack) {
      buttons.add(
        createHistoryButton(Icons.arrow_back, l10n.historyBack, backHistory),
      );
    }

    buttons.add(
      createHistoryButton(
        Icons.close,
        l10n.historyClose,
        () => setState(() => showHistory = false),
      ),
    );

    if (canGoForward) {
      buttons.add(
        createHistoryButton(
          Icons.arrow_forward,
          l10n.historyForward,
          forwardHistory,
        ),
      );
    }
    return Align(
      alignment: Alignment.bottomCenter,
      child: Padding(
        padding: EdgeInsets.only(
          bottom: 40 + MediaQuery.paddingOf(context).bottom,
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(32),
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 10.0, sigmaY: 10.0),
            child: Container(
              constraints: const BoxConstraints(minHeight: 48),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surfaceContainer
                    .withAlpha(123),
                borderRadius: BorderRadius.circular(32),
                border: Border.all(
                  color: Theme.of(context).colorScheme.outline,
                  width: 0.5,
                ),
              ),
              child: Row(mainAxisSize: MainAxisSize.min, children: buttons),
            ),
          ),
        ),
      ),
    );
  }

  Widget readingInfoWidget() {
    if (chapterCurrentPage == 0 && percentage == 0.0) {
      return const SizedBox();
    }

    final readingInfoColor = Color(int.parse('0x$textColor')).withAlpha(150);
    final iconColor = Color(int.parse('0x$textColor'));

    Widget getWidget(ReadingInfoEnum readingInfoEnum, TextStyle textStyle) {
      final batteryTextStyle = TextStyle(
        color: iconColor,
        fontSize: (textStyle.fontSize ?? 10) - 1,
      );
      final batteryIconSize = (textStyle.fontSize ?? 10) * 2.7;

      final chapterTitleWidget = Text(
        (chapterCurrentPage == 1 ? widget.book.title : chapterTitle),
        style: textStyle,
      );

      final chapterProgressWidget = Text(
        '$chapterCurrentPage/$chapterTotalPages',
        style: textStyle,
      );

      final bookProgressWidget = Text(
        '${(percentage * 100).toStringAsFixed(2)}%',
        style: textStyle,
      );

      final timeWidget = MinuteClock(textStyle: textStyle);

      final batteryWidget = FutureBuilder(
        future: Battery().batteryLevel,
        builder: (context, snapshot) {
          if (snapshot.hasData) {
            return Stack(
              alignment: Alignment.center,
              children: [
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    0,
                    (textStyle.fontSize ?? 10) * 0.08,
                    2,
                    0,
                  ),
                  child: Text('${snapshot.data}', style: batteryTextStyle),
                ),
                Icon(
                  HeroIcons.battery_0,
                  size: batteryIconSize,
                  color: iconColor,
                ),
              ],
            );
          } else {
            return const SizedBox();
          }
        },
      );

      Widget batteryAndTimeWidget() => Row(
        mainAxisSize: MainAxisSize.min,
        children: [batteryWidget, const SizedBox(width: 5), timeWidget],
      );

      switch (readingInfoEnum) {
        case ReadingInfoEnum.chapterTitle:
          return chapterTitleWidget;
        case ReadingInfoEnum.chapterProgress:
          return chapterProgressWidget;
        case ReadingInfoEnum.bookProgress:
          return bookProgressWidget;
        case ReadingInfoEnum.battery:
          return batteryWidget;
        case ReadingInfoEnum.time:
          return timeWidget;
        case ReadingInfoEnum.batteryAndTime:
          return batteryAndTimeWidget();
        case ReadingInfoEnum.none:
          return const SizedBox(width: 30);
      }
    }

    final readingInfo = Prefs().readingInfo;

    final headerTextStyle = TextStyle(
      color: readingInfoColor,
      fontSize: readingInfo.header.fontSize,
    );
    final footerTextStyle = TextStyle(
      color: readingInfoColor,
      fontSize: readingInfo.footer.fontSize,
    );

    List<Widget> headerWidgets = [
      getWidget(readingInfo.header.left, headerTextStyle),
      getWidget(readingInfo.header.center, headerTextStyle),
      getWidget(readingInfo.header.right, headerTextStyle),
    ];

    List<Widget> footerWidgets = [
      getWidget(readingInfo.footer.left, footerTextStyle),
      getWidget(readingInfo.footer.center, footerTextStyle),
      getWidget(readingInfo.footer.right, footerTextStyle),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.only(
            top: readingInfo.header.verticalMargin,
            left: readingInfo.header.leftMargin,
            right: readingInfo.header.rightMargin,
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: headerWidgets,
          ),
        ),
        const Spacer(),
        Padding(
          padding: EdgeInsets.only(
            bottom: readingInfo.footer.verticalMargin,
            left: readingInfo.footer.leftMargin,
            right: readingInfo.footer.rightMargin,
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: footerWidgets,
          ),
        ),
      ],
    );
  }

  Widget buildWebviewWithIOSWorkaround(
    BuildContext context,
    String url,
    String initialCfi,
  ) {
    final generatedUrl = generateUrl(
      url,
      initialCfi,
      bookId: book.id,
      backgroundColor: backgroundColor,
      textColor: textColor,
      isDarkMode: Theme.of(context).brightness == Brightness.dark,
    );

    final webView = EpubWebView(
      url: generatedUrl,
      webViewEnvironment: webViewEnvironment,
      initialSettings: initialSettings,
      contextMenu: contextMenu,
      onWebViewCreated: onWebViewCreated,
      onConsoleMessage: webviewConsoleMessage,
    );

    if (!AnxPlatform.isIOS) {
      return SizedBox.expand(child: webView);
    }

    return SizedBox.expand(
      child: Stack(
        children: [
          webView,
          Positioned.fill(
            child: PointerInterceptor(
              intercepting: !_isTopOfNavigationStack,
              debug: false,
              child: const SizedBox.expand(),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final url = 'http://127.0.0.1:${Server().port}/book/$_readerFile';
    String initialCfi = widget.cfi ?? widget.book.lastReadPosition;

    return Listener(
      onPointerSignal: (event) {
        _handlePointerEvents(event);
      },
      child: Scaffold(
        resizeToAvoidBottomInset: false,
        body: Stack(
          children: [
            buildWebviewWithIOSWorkaround(context, url, initialCfi),
            readingInfoWidget(),
            if (showHistory) _buildHistoryCapsule(),
            ReadingTranslationShortcut(
              controller: readingTranslation,
              onPressed: openReadingTranslation,
            ),
            if (Prefs().animateBooks)
              SizedBox.expand(
                child: IgnorePointer(
                  ignoring: true,
                  child: FadeTransition(
                    opacity: _animation!,
                    child: BookCover(book: widget.book),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
