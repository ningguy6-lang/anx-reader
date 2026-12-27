import 'package:anx_reader/widgets/common/reader_slider.dart';
import 'package:anx_reader/widgets/common/reader_dropdown.dart';
import 'package:anx_reader_ui/anx_ui.dart' as ui;
import 'package:anx_reader/widgets/settings/setting_focus.dart';
import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/models/book_style.dart';
import 'package:anx_reader/page/settings_page/subpage/font_manager.dart';
import 'package:anx_reader/widgets/icon_and_text.dart';
import 'package:anx_reader/widgets/reading_page/more_settings/more_settings.dart';
import 'package:anx_reader/widgets/reading_page/widget_title.dart';
import 'package:anx_reader/dao/theme.dart';

import 'package:anx_reader/models/read_theme.dart';
import 'package:anx_reader/page/book_player/epub_player.dart';
import 'package:anx_reader/widgets/reading_page/widgets/bgimg_selector.dart';
import 'package:anx_reader/widgets/reading_page/widgets/typography_selector.dart';
import 'package:flutter/material.dart';

import 'theme_editor.dart';

enum PageTurn {
  noAnimation,
  slide,
  scroll,
  horizontalScroll,
  curl,
  cover;

  bool get isScrolling => this == scroll || this == horizontalScroll;
  bool get isRightToLeft => this == horizontalScroll;

  String getLabel(BuildContext context) {
    switch (this) {
      case PageTurn.noAnimation:
        return L10n.of(context).noAnimation;
      case PageTurn.slide:
        return L10n.of(context).slide;
      case PageTurn.scroll:
        return L10n.of(context).scroll;
      case PageTurn.curl:
        return L10n.of(context).pageCurl;
      case PageTurn.cover:
        return L10n.of(context).pageCover;
      case PageTurn.horizontalScroll:
        return L10n.of(context).horizontalScroll;
    }
  }
}

class PageTurnStyleMenu extends StatelessWidget {
  const PageTurnStyleMenu({super.key, required this.onSelected});

  final ValueChanged<PageTurn> onSelected;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Prefs(),
      builder: (context, _) => ReaderDropdown<PageTurn>(
        label: L10n.of(context).readingPagePageTurningMethod,
        value: Prefs().pageTurnStyle,
        optionGlyphs: const {PageTurn.horizontalScroll: ui.AnxGlyph.left},
        options: {
          for (final value in PageTurn.values) value: value.getLabel(context),
        },
        onChanged: (value) {
          Prefs().pageTurnStyle = value;
          onSelected(value);
        },
      ),
    );
  }
}

class StyleWidget extends StatefulWidget {
  const StyleWidget({
    super.key,
    required this.themes,
    required this.epubPlayerKey,
    required this.setCurrentPage,
    required this.hideAppBarAndBottomBar,
    this.showTitle = true,
  });

  final bool showTitle;
  final List<ReadTheme> themes;
  final GlobalKey<EpubPlayerState> epubPlayerKey;
  final Function setCurrentPage;
  final Function hideAppBarAndBottomBar;

  @override
  StyleWidgetState createState() => StyleWidgetState();
}

class StyleWidgetState extends State<StyleWidget> {
  BookStyle bookStyle = Prefs().bookStyle;
  int? get currentThemeId => Prefs().resolveTheme(themes).id;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16.0),
      child: Column(
        children: [
          if (widget.showTitle)
            widgetTitle(
              L10n.of(context).readingPageStyle,
              ReadingSettings.theme,
            ),
          ListenableBuilder(
            listenable: Prefs(),
            builder: (context, _) {
              bookStyle = Prefs().bookStyle;
              return sliders();
            },
          ),
          const SizedBox(height: 10),
          SettingFocus.mark(
            context,
            L10n.of(context).pageTurningStyle,
            fontAndPageTurn(),
          ),
          const Divider(),
          Row(
            children: [
              Expanded(
                child: SettingFocus.mark(
                  context,
                  L10n.of(context).settingsAppearanceTheme,
                  themeSelector(),
                ),
              ),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                ),
                onPressed: () {
                  widget.setCurrentPage(const BgimgSelector());
                },
                icon: const Icon(Icons.arrow_forward_ios),
                iconAlignment: IconAlignment.end,
                label: Text(L10n.of(context).readingPageStyleBackground),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget fontAndPageTurn() {
    return Row(
      children: [
        Expanded(
          child: PageTurnStyleMenu(
            onSelected: (value) =>
                widget.epubPlayerKey.currentState?.changePageTurnStyle(value),
          ),
        ),
        const SizedBox(width: 5),
        Expanded(
          child: ListenableBuilder(
            listenable: Prefs().readingFontRevision,
            builder: (context, _) {
              final book = widget.epubPlayerKey.currentState?.widget.book;
              final face = Prefs().readingFontFor(book?.id);
              return OutlinedButton(
                key: const ValueKey('reading-font-manager'),
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => FontManagerPage(book: book),
                  ),
                ),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(0, 54),
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.text_fields, size: 20),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            '字体管理',
                            style: Theme.of(context).textTheme.labelSmall,
                          ),
                          Text(
                            face.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                    const Icon(Icons.chevron_right, size: 18),
                  ],
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Padding sliders() {
    return Padding(
      padding: const EdgeInsets.all(3.0),
      child: Column(
        children: [
          TypographySelector(
            onChanged: () =>
                widget.epubPlayerKey.currentState?.changeStyle(null),
          ),
          const SizedBox(height: 6),
          SettingFocus.mark(
            context,
            L10n.of(context).readingPageFontSize,
            fontSizeSlider(),
          ),
          SettingFocus.mark(
            context,
            L10n.of(context).readingPageLineSpacing,
            lineHeightAndParagraphSpacingSlider(),
          ),
        ],
      ),
    );
  }

  Row lineHeightAndParagraphSpacingSlider() {
    bool enabled = !Prefs().useBookStyles;
    return Row(
      children: [
        IconAndText(
          icon: const Icon(Icons.line_weight),
          text: L10n.of(context).readingPageLineSpacing,
        ),
        Expanded(
          child: ReaderSlider(
            value: bookStyle.lineHeight,
            onChanged: enabled
                ? (double value) {
                    setState(() {
                      bookStyle.lineHeight = value;
                      widget.epubPlayerKey.currentState?.changeStyle(bookStyle);
                      Prefs().saveBookStyleToPrefs(bookStyle);
                    });
                  }
                : null,
            min: BookStyle.minLine,
            max: BookStyle.maxScale,
            divisions: 37,
            label: L10n.of(context).readingPageLineSpacing,
            format: (value) => '${value.toStringAsFixed(2)}×',
          ),
        ),
        IconAndText(
          icon: const Icon(Icons.height),
          text: L10n.of(context).readingPageParagraphSpacing,
        ),
        Expanded(
          child: ReaderSlider(
            value: bookStyle.paragraphSpacing,
            onChanged: enabled
                ? (double value) {
                    setState(() {
                      bookStyle.paragraphSpacing = value;
                      widget.epubPlayerKey.currentState?.changeStyle(bookStyle);
                      Prefs().saveBookStyleToPrefs(bookStyle);
                    });
                  }
                : null,
            min: 0,
            max: 5,
            divisions: 10,
            label: L10n.of(context).readingPageParagraphSpacing,
            format: (value) => '${value.toStringAsFixed(1)} em',
          ),
        ),
      ],
    );
  }

  Row fontSizeSlider() {
    bool enabled = !Prefs().useBookStyles;
    return Row(
      children: [
        IconAndText(
          icon: const Icon(Icons.format_size),
          text: L10n.of(context).readingPageFontSize,
        ),
        Expanded(
          child: ReaderSlider(
            value: bookStyle.fontSize,
            onChanged: enabled
                ? (double value) {
                    setState(() {
                      bookStyle.fontSize = value;
                      widget.epubPlayerKey.currentState?.changeStyle(bookStyle);
                      Prefs().saveBookStyleToPrefs(bookStyle);
                    });
                  }
                : null,
            min: BookStyle.minFont,
            max: BookStyle.maxScale,
            divisions: 22,
            label: L10n.of(context).readingPageFontSize,
            format: (value) => '${(value * 100).round()}%',
          ),
        ),
      ],
    );
  }

  late List<ReadTheme> themes = widget.themes;
  bool _saving = false;
  @override
  void didUpdateWidget(covariant StyleWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.themes != widget.themes) themes = widget.themes;
  }

  Future<void> _select(ReadTheme theme, {bool manual = true}) async {
    if (_saving) return;
    _saving = true;
    final ok = await Prefs().saveReadThemeToPrefs(theme);
    _saving = false;
    if (!mounted) return;
    if (!ok) {
      _error();
      return;
    }
    if (manual && Prefs().autoAdjustReadingTheme) {
      Prefs().autoAdjustReadingTheme = false;
    }
    setState(() {});
    widget.epubPlayerKey.currentState?.changeTheme(
      Prefs().resolveTheme(themes),
    );
  }

  void _error() =>
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(L10n.of(context).commonError)));
  Future<void> _edit(ReadTheme? value) async {
    final result = await showDialog<ThemeResult>(
      context: context,
      barrierDismissible: false,
      builder: (_) => ThemeEditor(value),
    );
    if (!mounted || result == null) return;
    try {
      final fresh = await themeDao.selectThemes();
      if (!mounted) return;
      final selectedId = currentThemeId;
      setState(() => themes = fresh);
      if (result.deleted) {
        if (selectedId == result.theme.id ||
            Prefs().readTheme.id == result.theme.id) {
          await _select(fresh.firstWhere((t) => t.id == 1), manual: false);
        }
      } else if (value == null || selectedId == result.theme.id) {
        if (value != null && Prefs().autoAdjustReadingTheme) {
          widget.epubPlayerKey.currentState?.changeTheme(result.theme);
        } else {
          await _select(result.theme);
        }
      }
    } catch (_) {
      if (mounted) _error();
    }
  }

  Widget themeSelector() {
    final l = L10n.of(context);
    return SizedBox(
      height: 56,
      child: ListView.builder(
        scrollDirection: Axis.horizontal,
        itemCount: themes.length + 1,
        itemBuilder: (context, index) {
          if (index == themes.length) {
            return IconButton(
              tooltip: l.themeNew,
              onPressed: () => _edit(null),
              icon: const Icon(Icons.add),
            );
          }
          final theme = themes[index];
          final selected = theme.id == (currentThemeId ?? 1);
          final name = switch (theme.id) {
            1 => l.themeDay,
            2 => l.themeNight,
            _ => '${l.themeCustom} ${theme.id}',
          };
          return Semantics(
            label: name,
            selected: selected,
            button: true,
            onTap: () => _select(theme),
            onLongPress: () => _edit(theme),
            child: ExcludeSemantics(
              child: Tooltip(
                message: '$name · ${l.commonEdit}',
                child: InkWell(
                  borderRadius: BorderRadius.circular(28),
                  onTap: () => _select(theme),
                  onLongPress: () => _edit(theme),
                  onSecondaryTap: () => _edit(theme),
                  child: Container(
                    width: 48,
                    alignment: Alignment.center,
                    margin: const EdgeInsets.all(4),
                    decoration: BoxDecoration(
                      color: Color(int.parse(theme.backgroundColor, radix: 16)),
                      borderRadius: BorderRadius.circular(24),
                      border: Border.all(
                        color: selected
                            ? Theme.of(context).colorScheme.primary
                            : Colors.black38,
                        width: selected ? 3 : 1,
                      ),
                    ),
                    child: Text(
                      'A',
                      style: TextStyle(
                        fontSize: 18,
                        color: Color(int.parse(theme.textColor, radix: 16)),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
