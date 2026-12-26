import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/service/reading/reading_session.dart';
import 'package:anx_reader/constants/note_annotations.dart';
import 'package:anx_reader/enums/search_display_mode.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/main.dart';
import 'package:anx_reader/page/reader_handle.dart';
import 'package:anx_reader/service/translate/index.dart';
import 'package:anx_reader/service/tts/tts_handler.dart';
import 'package:anx_reader/utils/env_var.dart';
import 'package:anx_reader/utils/toast/common.dart';
import 'package:anx_reader/widgets/book_share/excerpt_share_service.dart';
import 'package:anx_reader/widgets/common/axis_flex.dart';
import 'package:anx_reader/widgets/icon_and_text.dart';
import 'package:anx_reader/widgets/voice/assistant_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:iconsx_plus/iconsx_plus.dart';
import 'package:url_launcher/url_launcher.dart';

class ExcerptMenu extends StatefulWidget {
  final String annoCfi;
  final String annoContent;
  final String? color, type;
  final VoidCallback? onEdit, onDelete, onPickColor;
  final ValueChanged<String>? onColor, onType;
  final Function() onClose;
  final bool footnote, pdf;
  final BoxDecoration decoration;
  final Function() toggleTranslationMenu;
  final void Function({bool? show, String? query}) toggleSearchMenu;
  final Axis axis;
  final bool reverse;

  const ExcerptMenu({
    super.key,
    required this.annoCfi,
    required this.annoContent,
    this.color,
    this.type,
    this.onEdit,
    this.onPickColor,
    this.onDelete,
    this.onColor,
    this.onType,
    required this.onClose,
    required this.footnote,
    this.pdf = false,
    required this.decoration,
    required this.toggleTranslationMenu,
    required this.toggleSearchMenu,
    required this.axis,
    required this.reverse,
  });

  @override
  ExcerptMenuState createState() => ExcerptMenuState();
}

class ExcerptMenuState extends State<ExcerptMenu> {
  bool deleteConfirm = false;
  Icon deleteIcon() {
    return deleteConfirm
        ? const Icon(EvaIcons.close_circle, color: Colors.red)
        : const Icon(Icons.delete);
  }

  void deleteHandler() {
    if (deleteConfirm) {
      widget.onDelete?.call();
    } else {
      setState(() => deleteConfirm = true);
    }
  }

  Widget iconButton({
    required Icon icon,
    required String label,
    bool? selected,
    required VoidCallback onPressed,
  }) {
    return Semantics(
      selected: selected,
      child: IconButton(
        tooltip: label,
        constraints: const BoxConstraints(minHeight: 48, minWidth: 48),
        icon: icon,
        onPressed: onPressed,
      ),
    );
  }

  Widget colorButton(String color) {
    final index = notesColors.indexOf(color);
    final names = L10n.of(context).colorNames.split(',');
    return iconButton(
      label: index >= 0 && index < names.length ? names[index] : '#$color',
      selected: normalizeAnnotationColor(widget.color ?? '') == color,
      icon: Icon(Icons.circle, color: annotationHexToColor(color, alpha: 0x88)),
      onPressed: () {
        widget.onColor?.call(color);
      },
    );
  }

  Widget typeButton(String type, IconData icon) {
    return iconButton(
      label: type == 'highlight'
          ? L10n.of(context).readerHighlight
          : L10n.of(context).readerUnderline,
      selected: widget.type == type,
      icon: Icon(
        icon,
        color: widget.type == type
            ? annotationHexToColor(widget.color ?? '')
            : null,
      ),
      onPressed: () {
        widget.onType?.call(type);
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final handle = ReaderScope.of(context);
    final stillHere = handle?.capture();
    final l = L10n.of(context);
    final colors = Prefs().annotationColors;
    final selected = normalizeAnnotationColor(widget.color ?? '', fallback: '');
    Widget annotationMenu = Container(
      padding: const EdgeInsets.all(6),
      decoration: widget.decoration,
      child: AxisFlex(
        axis: widget.axis,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (widget.onDelete != null)
            iconButton(
              label: deleteConfirm ? l.readerDeleteConfirm : l.commonDelete,
              onPressed: deleteHandler,
              icon: deleteIcon(),
            ),
          for (final type in notesType) typeButton(type.type, type.icon),
          if (widget.onPickColor != null)
            iconButton(
              label: l.annotationColorPaletteTitle,
              icon: const Icon(Icons.palette_outlined),
              onPressed: widget.onPickColor!,
            ),
          for (final color in colors) colorButton(color),
          if (selected.isNotEmpty && !colors.contains(selected))
            colorButton(selected),
        ],
      ),
    );

    final actions = <Widget>[
      ListenableBuilder(
        listenable: Prefs(),
        builder: (context, _) => IconAndText(
          key: const ValueKey('selection-translate'),
          compact: true,
          onTap: widget.toggleTranslationMenu,
          icon: Icon(
            Icons.translate,
            color: Theme.of(context).colorScheme.primary,
          ),
          text: Prefs().translateService == TranslateService.ai
              ? L10n.of(context).selectionAiTranslate
              : L10n.of(context).contextMenuTranslate,
        ),
      ),
      // copy
      IconAndText(
        compact: true,
        onTap: () {
          Clipboard.setData(ClipboardData(text: widget.annoContent));
          AnxToast.show(L10n.of(context).notesPageCopied);
          widget.onClose();
        },
        icon: const Icon(EvaIcons.copy),
        text: L10n.of(context).contextMenuCopy,
      ),
      // Web search
      IconAndText(
        compact: true,
        onTap: () {
          final displayMode = Prefs().searchDisplayMode;
          final engine = Prefs().selectedSearchEngine;
          final query = widget.annoContent;

          switch (displayMode) {
            case SearchDisplayMode.popup:
              widget.toggleSearchMenu(show: true, query: query);
              break;
            case SearchDisplayMode.fullScreen:
              widget.onClose();
              launchUrl(
                Uri.parse(engine.buildUrl(query)),
                mode: LaunchMode.inAppWebView,
              );
              break;
            case SearchDisplayMode.external:
              widget.onClose();
              launchUrl(
                Uri.parse(engine.buildUrl(query)),
                mode: LaunchMode.externalApplication,
              );
              break;
          }
        },
        secondary: true,
        icon: const Icon(EvaIcons.globe),
        text: L10n.of(context).contextMenuSearch,
      ),
      // narrate
      IconAndText(
        compact: true,
        onTap: () async {
          widget.onClose();
          final playerState = handle?.player;
          if (playerState == null) return;

          // Stop existing TTS playback if any
          await audioHandler.stop();
          if (handle == null || stillHere?.call() != true) return;

          // Now initialize TTS - it will use the current (updated) position
          await TtsHandler().init(
            () => playerState.initTts(fromCfi: widget.annoCfi),
            playerState.ttsNext,
            playerState.ttsPrev,
            reader: handle,
          );

          // Start TTS - audioHandler.play() will call TTS speak
          if (stillHere?.call() == true) await audioHandler.play();
        },
        secondary: true,
        icon: const Icon(Icons.headphones),
        text: L10n.of(context).contextMenuNarrate,
      ),
      // edit note
      if (!widget.footnote)
        IconAndText(
          compact: true,
          onTap: widget.onEdit,
          icon: const Icon(EvaIcons.edit_2_outline),
          text: L10n.of(context).contextMenuWriteIdea,
        ),
      if (EnvVar.enableAIFeature)
        IconAndText(
          compact: true,
          onTap: () {
            final excerpt = widget.annoContent;
            final navigator = Navigator.of(context, rootNavigator: true);
            widget.onClose();
            openVoiceAssistant(navigator.overlay!.context, excerpt: excerpt);
          },
          secondary: true,
          icon: const Icon(Icons.mic_none_rounded),
          text: l.menuAskVoice,
        ),
      // AI chat
      if (EnvVar.enableAIFeature)
        IconAndText(
          compact: true,
          onTap: () async {
            final player = handle?.player;
            if (player == null) return;
            final text = widget.annoContent;
            final cfi = widget.annoCfi;
            widget.onClose();
            try {
              final quote = await player.source.read(cfi: cfi);
              if (stillHere?.call() != true ||
                  !quote.readable ||
                  quote.text != SourceRange.normalize(text) ||
                  !player.mounted) {
                throw StateError('选区无法验证');
              }
              await handle?.page?.showAiChat(content: text, quote: quote);
            } catch (_) {
              AnxToast.show('未能核对原文，请重新选择原书文字');
            }
          },
          icon: const Icon(EvaIcons.message_circle_outline),
          text: l.menuAsk,
        ),
      // share
      IconAndText(
        compact: true,
        onTap: () {
          final player = handle?.player;
          if (player == null) return;
          widget.onClose();
          ExcerptShareService.showShareExcerpt(
            context: context,
            bookTitle: player.book.title,
            author: player.book.author,
            excerpt: widget.annoContent,
            chapter: player.chapterTitle,
          );
        },
        secondary: true,
        icon: const Icon(EvaIcons.share_outline),
        text: L10n.of(context).contextMenuShare,
      ),
    ];
    final extra = <IconAndText>[];
    final primary = <Widget>[];
    final available = widget.axis == Axis.horizontal
        ? MediaQuery.sizeOf(context).width
        : MediaQuery.sizeOf(context).height;
    final compact =
        available < actions.length * (Prefs().showActionLabels ? 70 : 50) + 36;
    for (final action in actions) {
      if (compact && action is IconAndText && action.secondary) {
        extra.add(action);
      } else {
        primary.add(action);
      }
    }
    final operatorMenu = Container(
      decoration: widget.decoration,
      child: AxisFlex(
        axis: widget.axis,
        mainAxisSize: MainAxisSize.min,
        children: [
          ...primary,
          if (widget.pdf)
            iconButton(
              label: l.pdfSelectionHint,
              icon: const Icon(Icons.info_outline),
              onPressed: () => showDialog<void>(
                context: context,
                builder: (ctx) => AlertDialog(
                  content: Text(l.pdfSelectionHint),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: Text(MaterialLocalizations.of(ctx).okButtonLabel),
                    ),
                  ],
                ),
              ),
            ),
          if (extra.isNotEmpty)
            PopupMenuButton<IconAndText>(
              tooltip: l.menuExtra,
              icon: const Icon(Icons.more_horiz),
              onSelected: (action) => action.onTap?.call(),
              itemBuilder: (_) => [
                for (final action in extra)
                  PopupMenuItem(
                    value: action,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        action.icon,
                        const SizedBox(width: 12),
                        Flexible(child: Text(action.text)),
                      ],
                    ),
                  ),
              ],
            ),
        ],
      ),
    );

    return Expanded(
      child: AxisFlex(
        reverse: widget.reverse,
        axis: flipAxis(widget.axis),
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.start,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AxisFlex(
            axis: flipAxis(widget.axis),
            reverse: widget.reverse,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SingleChildScrollView(
                scrollDirection: widget.axis,
                child: operatorMenu,
              ),
              const SizedBox.square(dimension: 10),
              if (!widget.footnote)
                SingleChildScrollView(
                  scrollDirection: widget.axis,
                  child: annotationMenu,
                ),
            ],
          ),
        ],
      ),
    );
  }
}
